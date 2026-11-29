<?php
/** Customer checkout, order placement, and customer-owned order history. */
declare(strict_types=1);

ob_start();
require_once __DIR__ . '/../config/env.php';
require_once __DIR__ . '/../utils/response.php';
require_once __DIR__ . '/../config/session.php';
require_once __DIR__ . '/../config/database.php';
require_once __DIR__ . '/../utils/csrf.php';
require_once __DIR__ . '/../middleware/auth.php';
require_once __DIR__ . '/../utils/validation.php';
require_once __DIR__ . '/../utils/cart_rules.php';
require_once __DIR__ . '/../utils/checkout_rules.php';

set_exception_handler(static function (Throwable $error): void {
    error_log('Checkout request error: ' . $error->getMessage());
    errorResponse('Checkout is temporarily unavailable.', 503);
});

requireAuth();
$db = getDB();
requireDatabaseRole($db, 'customer');
$customerId = (int) $_SESSION['user_id'];
$action = is_string($_GET['action'] ?? null) ? $_GET['action'] : 'orders';
$method = strtoupper($_SERVER['REQUEST_METHOD'] ?? 'GET');

if ($action === 'place') {
    requireMethod('POST');
    if (!validateCsrfToken()) errorResponse('Invalid or missing CSRF token.', 403);
    $body = getJsonBody();
    $address = normalizeCheckoutAddress($body['address'] ?? null);
    if ($address['errors']) errorResponse('Check the delivery information and try again.', 422, ['errors' => $address['errors']]);
    placeCustomerOrder($db, $customerId, $address['value']);
}

if ($method !== 'GET') errorResponse('This checkout action only supports GET.', 405);
requireCheckoutSchema($db);

if ($action === 'orders') {
    listCustomerOrders($db, $customerId);
}

if ($action === 'order') {
    $orderId = filter_var($_GET['id'] ?? null, FILTER_VALIDATE_INT, ['options' => ['min_range' => 1]]);
    if ($orderId === false) errorResponse('A valid order reference is required.', 422);
    $order = fetchCustomerOrder($db, (int) $orderId, $customerId);
    if (!$order) errorResponse('Order not found.', 404);
    successResponse(['order' => $order]);
}

errorResponse('Unknown checkout action.', 404);

function requireCheckoutSchema(PDO $db): void {
    $stmt = $db->prepare(
        "SELECT COUNT(DISTINCT CONCAT(TABLE_NAME, '.', COLUMN_NAME))
         FROM information_schema.COLUMNS
         WHERE TABLE_SCHEMA = DATABASE() AND (
           (TABLE_NAME = 'orders' AND COLUMN_NAME IN ('payment_method', 'payment_status')) OR
           (TABLE_NAME = 'order_items' AND COLUMN_NAME IN ('condition_snapshot', 'fulfillment_note', 'fulfillment_updated_at', 'inventory_committed'))
         )"
    );
    $stmt->execute();
    if ((int) $stmt->fetchColumn() !== 6) {
        errorResponse('Apply database/migrations/2026_11_29_phase9_checkout.sql before using checkout.', 503, ['code' => 'migration_required']);
    }
}

function placeCustomerOrder(PDO $db, int $customerId, array $address): never {
    requireCheckoutSchema($db);
    $db->beginTransaction();
    try {
        // Serialize checkouts for one account. The cart rows and listings are then locked in
        // listing order so simultaneous requests cannot oversell or clear newly added items.
        $accountStmt = $db->prepare('SELECT id, role, account_status FROM users WHERE id = ? FOR UPDATE');
        $accountStmt->execute([$customerId]);
        $account = $accountStmt->fetch(PDO::FETCH_ASSOC);
        if (!$account || $account['role'] !== 'customer' || $account['account_status'] !== 'active') {
            $db->rollBack(); errorResponse('An active customer account is required to place an order.', 403);
        }

        $cartStmt = $db->prepare(
            "SELECT ci.id AS cart_item_id, ci.listing_id, ci.quantity,
                    b.id, b.title, b.author, b.`condition`, b.price, b.`format`, b.`source`, b.stock_quantity,
                    b.listing_status, b.publication_status, b.availability, b.archived_at, b.seller_id,
                    seller.role AS seller_role, seller.account_status AS seller_account_status,
                    seller.is_verified AS seller_is_verified,
                    CASE WHEN b.`source` = 'bookify' THEN 'Bookify' ELSE COALESCE(NULLIF(sp.store_name, ''), NULLIF(CONCAT_WS(' ', seller.first_name, seller.last_name), ''), 'Seller') END AS seller_name,
                    CASE WHEN EXISTS (
                      SELECT 1 FROM seller_applications sa WHERE sa.user_id = b.seller_id AND sa.status = 'approved'
                    ) THEN 1 ELSE 0 END AS seller_application_approved,
                    creator.role AS creator_role
             FROM cart_items ci
             LEFT JOIN book_listings b ON b.id = ci.listing_id
             LEFT JOIN seller_profiles sp ON sp.user_id = b.seller_id
             LEFT JOIN users seller ON seller.id = b.seller_id
             LEFT JOIN users creator ON creator.id = b.created_by
             WHERE ci.customer_id = ? ORDER BY ci.listing_id ASC, ci.id ASC FOR UPDATE"
        );
        $cartStmt->execute([$customerId]);
        $rows = $cartStmt->fetchAll(PDO::FETCH_ASSOC);
        if (!$rows) { $db->rollBack(); errorResponse('Your cart is empty.', 422, ['code' => 'empty_cart']); }

        $lines = [];
        $cartIds = [];
        $sellerItems = false;
        $hasPhysicalItems = false;
        foreach ($rows as $row) {
            $quantity = (int) $row['quantity'];
            if ($row['id'] === null) {
                $db->rollBack(); errorResponse('A book in your cart is no longer available. Remove it and try again.', 409);
            }
            $eligibility = evaluateCartListingEligibility($row, $quantity);
            if (!$eligibility['eligible']) {
                $db->rollBack(); errorResponse((string) $eligibility['reason'], 409, ['code' => 'cart_item_unavailable', 'listing_id' => (int) $row['listing_id']]);
            }
            $unitPriceCents = checkoutMoneyToCents((string) $row['price']);
            if ($unitPriceCents === null || $unitPriceCents <= 0) {
                $db->rollBack(); errorResponse('A book price is invalid. Refresh the cart before trying again.', 409);
            }
            $line = $row;
            $line['cart_item_id'] = (int) $row['cart_item_id'];
            $line['listing_id'] = (int) $row['listing_id'];
            $line['quantity'] = $quantity;
            $line['unit_price_cents'] = $unitPriceCents;
            $line['seller_id'] = $row['source'] === 'seller' ? (int) $row['seller_id'] : null;
            $lines[] = $line;
            $cartIds[] = (int) $row['cart_item_id'];
            $sellerItems = $sellerItems || $row['source'] === 'seller';
            $hasPhysicalItems = $hasPhysicalItems || $row['format'] === 'Physical';
        }

        $subtotalCents = checkoutSubtotalCents($lines);
        if ($subtotalCents === null) {
            $db->rollBack(); errorResponse('The order total is outside the supported range.', 422);
        }
        $deliveryFeeCents = checkoutDeliveryFeeCents($hasPhysicalItems);
        $totalCents = $subtotalCents + $deliveryFeeCents;
        if ($totalCents > 9_999_999_999) {
            $db->rollBack(); errorResponse('The order total is outside the supported range.', 422);
        }
        $initialStatus = $sellerItems ? 'awaiting_seller_confirmation' : 'confirmed';
        $insertOrder = $db->prepare(
            'INSERT INTO orders
             (customer_id, status, subtotal, delivery_fee, total, payment_method, payment_status,
              recipient_name, recipient_phone, address_line, barangay, city, province, region, postal_code)
             VALUES (?, ?, ?, ?, ?, \'cash_on_delivery\', \'pending\', ?, ?, ?, ?, ?, ?, ?, ?)'
        );
        $insertOrder->execute([
            $customerId, $initialStatus, checkoutCentsToMoney($subtotalCents),
            checkoutCentsToMoney($deliveryFeeCents), checkoutCentsToMoney($totalCents),
            $address['recipient_name'], $address['recipient_phone'], $address['address_line'],
            $address['barangay'], $address['city'], $address['province'], $address['region'], $address['postal_code'],
        ]);
        $orderId = (int) $db->lastInsertId();

        $insertItem = $db->prepare(
            'INSERT INTO order_items
             (order_id, book_listing_id, seller_id, listing_source, title_snapshot, author_snapshot,
              condition_snapshot, format_snapshot, quantity, unit_price, fulfillment_status, inventory_committed)
             VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, 1)'
        );
        $decrementStock = $db->prepare('UPDATE book_listings SET stock_quantity = stock_quantity - ? WHERE id = ? AND stock_quantity >= ?');
        foreach ($lines as $line) {
            $decrementStock->execute([$line['quantity'], $line['listing_id'], $line['quantity']]);
            if ($decrementStock->rowCount() !== 1) {
                $db->rollBack(); errorResponse('A book no longer has enough stock. Refresh the cart and try again.', 409, ['code' => 'insufficient_stock', 'listing_id' => $line['listing_id']]);
            }
            $insertItem->execute([
                $orderId, $line['listing_id'], $line['seller_id'], $line['source'],
                (string) $line['title'], (string) $line['author'], (string) $line['condition'],
                (string) $line['format'], $line['quantity'], checkoutCentsToMoney($line['unit_price_cents']),
                $line['source'] === 'seller' ? 'pending' : 'confirmed',
            ]);
        }

        $placeholders = implode(',', array_fill(0, count($cartIds), '?'));
        $deleteCart = $db->prepare("DELETE FROM cart_items WHERE customer_id = ? AND id IN ({$placeholders})");
        $deleteCart->execute([$customerId, ...$cartIds]);
        if ($deleteCart->rowCount() !== count($cartIds)) {
            $db->rollBack(); errorResponse('Your cart changed during checkout. Refresh it and try again.', 409);
        }
        $createdAtStmt = $db->prepare('SELECT created_at FROM orders WHERE id = ? AND customer_id = ?');
        $createdAtStmt->execute([$orderId, $customerId]);
        $createdAt = (string) ($createdAtStmt->fetchColumn() ?: date('Y-m-d H:i:s'));
        $db->commit();

        successResponse([
            'message' => 'Your order has been placed.',
            'order' => [
                'id' => $orderId, 'status' => $initialStatus,
                'subtotal' => checkoutCentsToMoney($subtotalCents),
                'delivery_fee' => checkoutCentsToMoney($deliveryFeeCents),
                'total' => checkoutCentsToMoney($totalCents),
                'payment_method' => 'cash_on_delivery', 'payment_status' => 'pending',
                'created_at' => $createdAt, 'recipient_name' => $address['recipient_name'],
                'items' => array_map(static fn(array $line): array => [
                    'title_snapshot' => (string) $line['title'], 'author_snapshot' => (string) $line['author'],
                    'condition_snapshot' => (string) $line['condition'], 'format_snapshot' => (string) $line['format'],
                    'quantity' => $line['quantity'], 'unit_price' => checkoutCentsToMoney($line['unit_price_cents']),
                    'seller_name' => $line['source'] === 'bookify' ? 'Bookify' : (string) ($line['seller_name'] ?? 'Seller'),
                    'fulfillment_status' => $line['source'] === 'seller' ? 'pending' : 'confirmed',
                ], $lines),
            ],
        ], 201);
    } catch (Throwable $error) {
        if ($db->inTransaction()) $db->rollBack();
        throw $error;
    }
}

function listCustomerOrders(PDO $db, int $customerId): never {
    requireCheckoutSchema($db);
    $stmt = $db->prepare(
        'SELECT id, status, subtotal, delivery_fee, total, payment_method, payment_status,
                cancellation_status, created_at,
                (SELECT COUNT(*) FROM order_items i WHERE i.order_id = o.id) AS item_count
         FROM orders o WHERE customer_id = ? ORDER BY created_at DESC, id DESC LIMIT 50'
    );
    $stmt->execute([$customerId]);
    $orders = $stmt->fetchAll(PDO::FETCH_ASSOC);
    if ($orders) {
        $ids = array_map(static fn(array $order): int => (int) $order['id'], $orders);
        $placeholders = implode(',', array_fill(0, count($ids), '?'));
        $items = $db->prepare(
            "SELECT i.id, i.order_id, i.title_snapshot, i.author_snapshot, i.condition_snapshot,
                    i.format_snapshot, i.quantity, i.unit_price, i.fulfillment_status,
                    i.fulfillment_note,
                    CASE WHEN i.listing_source = 'bookify' THEN 'Bookify'
                         ELSE COALESCE(NULLIF(sp.store_name, ''), NULLIF(CONCAT_WS(' ', s.first_name, s.last_name), ''), 'Seller') END AS seller_name
             FROM order_items i LEFT JOIN seller_profiles sp ON sp.user_id = i.seller_id
             LEFT JOIN users s ON s.id = i.seller_id
             WHERE i.order_id IN ({$placeholders}) ORDER BY i.id"
        );
        $items->execute($ids);
        $grouped = [];
        foreach ($items->fetchAll(PDO::FETCH_ASSOC) as $item) $grouped[(int) $item['order_id']][] = $item;
        foreach ($orders as &$order) $order['items'] = $grouped[(int) $order['id']] ?? [];
        unset($order);
    }
    successResponse(['orders' => $orders]);
}

function fetchCustomerOrder(PDO $db, int $orderId, int $customerId): array|false {
    $stmt = $db->prepare(
        'SELECT id, status, subtotal, delivery_fee, total, payment_method, payment_status,
                recipient_name, recipient_phone, address_line, barangay, city, province, region, postal_code,
                cancellation_status, cancellation_reason, cancellation_requested_at, created_at, updated_at
         FROM orders WHERE id = ? AND customer_id = ? LIMIT 1'
    );
    $stmt->execute([$orderId, $customerId]);
    $order = $stmt->fetch(PDO::FETCH_ASSOC);
    if (!$order) return false;
    $items = $db->prepare(
        "SELECT i.id, i.title_snapshot, i.author_snapshot, i.condition_snapshot, i.format_snapshot,
                i.quantity, i.unit_price, i.fulfillment_status, i.fulfillment_note,
                CASE WHEN i.listing_source = 'bookify' THEN 'Bookify'
                     ELSE COALESCE(NULLIF(sp.store_name, ''), NULLIF(CONCAT_WS(' ', s.first_name, s.last_name), ''), 'Seller') END AS seller_name
         FROM order_items i LEFT JOIN seller_profiles sp ON sp.user_id = i.seller_id
         LEFT JOIN users s ON s.id = i.seller_id WHERE i.order_id = ? ORDER BY i.id"
    );
    $items->execute([$orderId]);
    $order['items'] = $items->fetchAll(PDO::FETCH_ASSOC);
    return $order;
}

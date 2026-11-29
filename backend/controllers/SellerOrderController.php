<?php
/** Seller-owned order lines and availability confirmation. */
declare(strict_types=1);

ob_start();
require_once __DIR__ . '/../config/env.php';
require_once __DIR__ . '/../utils/response.php';
require_once __DIR__ . '/../config/session.php';
require_once __DIR__ . '/../config/database.php';
require_once __DIR__ . '/../utils/csrf.php';
require_once __DIR__ . '/../middleware/auth.php';
require_once __DIR__ . '/../utils/cart_rules.php';
require_once __DIR__ . '/../utils/checkout_rules.php';

set_exception_handler(static function (Throwable $error): void {
    error_log('Seller orders error: ' . $error->getMessage());
    errorResponse('Seller order actions are temporarily unavailable.', 503);
});

requireAuth();
$db = getDB();
requireDatabaseRole($db, 'seller');
$sellerId = (int) $_SESSION['user_id'];
$action = is_string($_GET['action'] ?? null) ? $_GET['action'] : 'list';

if ($action === 'list') {
    requireMethod('GET');
    requireSellerOrderSchema($db);
    $stmt = $db->prepare(
        "SELECT i.id AS item_id, i.order_id, i.title_snapshot, i.author_snapshot,
                i.condition_snapshot, i.quantity, i.unit_price, i.fulfillment_status,
                i.fulfillment_note, i.fulfillment_updated_at, i.created_at, o.status AS order_status,
                CONCAT(c.first_name, ' ', c.last_name) AS customer_name, o.city, o.province
         FROM order_items i INNER JOIN orders o ON o.id = i.order_id
         INNER JOIN users c ON c.id = o.customer_id
         WHERE i.seller_id = ? ORDER BY i.created_at DESC, i.order_id DESC, i.id DESC LIMIT 100"
    );
    $stmt->execute([$sellerId]);
    successResponse(['items' => $stmt->fetchAll(PDO::FETCH_ASSOC)]);
}

if ($action !== 'decision') errorResponse('Unknown seller order action.', 404);
requireMethod('POST');
if (!validateCsrfToken()) errorResponse('Invalid or missing CSRF token.', 403);
requireSellerOrderSchema($db);
$body = getJsonBody();
$itemId = filter_var($body['item_id'] ?? null, FILTER_VALIDATE_INT, ['options' => ['min_range' => 1]]);
$decision = $body['decision'] ?? null;
$note = is_string($body['note'] ?? null) ? trim(strip_tags($body['note'])) : '';
if ($itemId === false) errorResponse('A valid order item is required.', 422);
if (!in_array($decision, ['confirmed', 'declined'], true)) errorResponse('Choose whether you can fulfill this item.', 422);
if ($decision === 'declined' && $note === '') errorResponse('Add a short note explaining why this item cannot be fulfilled.', 422);
if (mb_strlen($note) > 1000) errorResponse('The seller note is too long.', 422);
decideSellerOrderItem($db, $sellerId, (int) $itemId, $decision, $note);

function requireSellerOrderSchema(PDO $db): void {
    $stmt = $db->prepare(
        "SELECT COUNT(DISTINCT CONCAT(TABLE_NAME, '.', COLUMN_NAME))
         FROM information_schema.COLUMNS WHERE TABLE_SCHEMA = DATABASE() AND (
           (TABLE_NAME = 'orders' AND COLUMN_NAME IN ('payment_method', 'payment_status')) OR
           (TABLE_NAME = 'order_items' AND COLUMN_NAME IN ('condition_snapshot', 'fulfillment_note', 'fulfillment_updated_at', 'inventory_committed'))
         )"
    );
    $stmt->execute();
    if ((int) $stmt->fetchColumn() !== 6) errorResponse('Apply the Phase 9 checkout migration before managing seller orders.', 503, ['code' => 'migration_required']);
}

function decideSellerOrderItem(PDO $db, int $sellerId, int $itemId, string $decision, string $note): never {
    $lookup = $db->prepare('SELECT order_id FROM order_items WHERE id = ? AND seller_id = ? LIMIT 1');
    $lookup->execute([$itemId, $sellerId]);
    $orderId = $lookup->fetchColumn();
    if (!$orderId) errorResponse('Order item not found.', 404);

    $db->beginTransaction();
    try {
        $orderStmt = $db->prepare('SELECT status FROM orders WHERE id = ? FOR UPDATE');
        $orderStmt->execute([(int) $orderId]);
        $order = $orderStmt->fetch(PDO::FETCH_ASSOC);
        if (!$order) { $db->rollBack(); errorResponse('Order not found.', 404); }
        $itemStmt = $db->prepare(
            'SELECT id, order_id, book_listing_id, quantity, fulfillment_status, inventory_committed
             FROM order_items WHERE id = ? AND seller_id = ? FOR UPDATE'
        );
        $itemStmt->execute([$itemId, $sellerId]);
        $item = $itemStmt->fetch(PDO::FETCH_ASSOC);
        if (!$item) { $db->rollBack(); errorResponse('Order item not found.', 404); }
        if ($order['status'] !== 'awaiting_seller_confirmation' || $item['fulfillment_status'] !== 'pending') {
            $db->rollBack(); errorResponse('This order item has already been decided or is no longer awaiting seller confirmation.', 409);
        }

        $inventoryCommitted = (int) $item['inventory_committed'] === 1;
        if ($decision === 'declined' && $inventoryCommitted && $item['book_listing_id'] !== null) {
            $restore = $db->prepare('UPDATE book_listings SET stock_quantity = stock_quantity + ? WHERE id = ?');
            $restore->execute([(int) $item['quantity'], (int) $item['book_listing_id']]);
            $inventoryCommitted = false;
        }
        if ($decision === 'confirmed') {
            $listingStmt = $db->prepare(
                "SELECT b.id, b.price, b.`format`, b.`source`, b.stock_quantity, b.listing_status,
                        b.publication_status, b.availability, b.archived_at, b.seller_id,
                        seller.role AS seller_role, seller.account_status AS seller_account_status,
                        seller.is_verified AS seller_is_verified,
                        CASE WHEN EXISTS (SELECT 1 FROM seller_applications sa WHERE sa.user_id = b.seller_id AND sa.status = 'approved') THEN 1 ELSE 0 END AS seller_application_approved,
                        creator.role AS creator_role
                 FROM book_listings b LEFT JOIN users seller ON seller.id = b.seller_id
                 LEFT JOIN users creator ON creator.id = b.created_by
                 WHERE b.id = ? FOR UPDATE"
            );
            $listingStmt->execute([(int) $item['book_listing_id']]);
            $listing = $listingStmt->fetch(PDO::FETCH_ASSOC);
            if ($listing && $inventoryCommitted) {
                // The quantity for this new checkout is already held in inventory. Restore that
                // item's reserved quantity only for the eligibility check, not in the database.
                $listing['stock_quantity'] = max((int) $listing['stock_quantity'], (int) $item['quantity']);
            }
            $eligibility = $listing ? evaluateCartListingEligibility($listing, (int) $item['quantity']) : ['eligible' => false, 'reason' => 'This book is no longer available.'];
            if (!$eligibility['eligible']) {
                $db->rollBack(); errorResponse((string) $eligibility['reason'], 409);
            }
            if (!$inventoryCommitted) {
                $decrement = $db->prepare('UPDATE book_listings SET stock_quantity = stock_quantity - ? WHERE id = ? AND stock_quantity >= ?');
                $decrement->execute([(int) $item['quantity'], (int) $item['book_listing_id'], (int) $item['quantity']]);
                if ($decrement->rowCount() !== 1) { $db->rollBack(); errorResponse('There is not enough stock to confirm this item.', 409); }
            }
            $inventoryCommitted = true;
        }
        $updateItem = $db->prepare('UPDATE order_items SET fulfillment_status = ?, fulfillment_note = ?, fulfillment_updated_at = NOW(), inventory_committed = ? WHERE id = ? AND fulfillment_status = \'pending\'');
        $updateItem->execute([$decision, $decision === 'declined' ? $note : null, $inventoryCommitted ? 1 : 0, $itemId]);
        if ($updateItem->rowCount() !== 1) { $db->rollBack(); errorResponse('This order item has already been decided.', 409); }

        $totals = $db->prepare(
            'SELECT COALESCE(SUM(quantity * unit_price), 0) AS subtotal,
                    COALESCE(SUM(fulfillment_status = \'pending\'), 0) AS pending_count,
                    COALESCE(SUM(fulfillment_status <> \'declined\'), 0) AS active_count,
                    COALESCE(SUM(fulfillment_status <> \'declined\' AND format_snapshot = \'Physical\'), 0) AS physical_count
             FROM order_items WHERE order_id = ?'
        );
        $totals->execute([(int) $orderId]);
        $summary = $totals->fetch(PDO::FETCH_ASSOC);
        $subtotalCents = checkoutMoneyToCents((string) $summary['subtotal']);
        if ($subtotalCents === null) { $db->rollBack(); throw new RuntimeException('Order total could not be recalculated.'); }
        $feeCents = checkoutDeliveryFeeCents((int) $summary['physical_count'] > 0);
        $nextStatus = (string) $order['status'];
        if ((int) $summary['pending_count'] === 0) $nextStatus = (int) $summary['active_count'] === 0 ? 'cancelled' : 'confirmed';
        $updateOrder = $db->prepare('UPDATE orders SET status = ?, subtotal = ?, delivery_fee = ?, total = ? WHERE id = ?');
        $updateOrder->execute([
            $nextStatus, checkoutCentsToMoney($subtotalCents), checkoutCentsToMoney($feeCents),
            checkoutCentsToMoney($subtotalCents + $feeCents), (int) $orderId,
        ]);
        $db->commit();
    } catch (Throwable $error) {
        if ($db->inTransaction()) $db->rollBack();
        throw $error;
    }
    successResponse(['message' => $decision === 'confirmed' ? 'Item confirmed for fulfillment.' : 'Item marked as unavailable.']);
}

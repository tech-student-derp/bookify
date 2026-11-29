# Bookify Phase 9 — Checkout and Order Placement

## Inspection completed before implementation

The checkout work was based on the current local MariaDB schema inspected on 2026-11-29 (MariaDB 10.4.32), as well as the current controllers and screens.

- The persistent cart is in `cart_items`; `CartController.php` and `backend/utils/cart_rules.php` enforce customer ownership, physical-book-only eligibility, seller eligibility, current listing state, and available stock. Opening checkout does not reserve inventory.
- The live schema already had `orders`, `order_items`, and `deliveries`. `orders` already stores recipient/address fields, order lifecycle status, subtotal, delivery fee, and total. `order_items` already stores listing/seller references, title/author/format snapshots, quantity, price, fulfillment state, and commission fields.
- There was no checkout/order-placement API, no customer-owned order-history API, no seller order-action API, and no payment method/status columns. The customer Orders tab and seller orders screen were placeholders. Seller item fulfillment statuses existed in the schema but had no seller-facing workflow.
- The account model has a contact number but no saved customer delivery-address feature. Checkout collects the delivery address and stores it on the order, using the existing order fields.
- Notification records are derived from account-owned database rows and use the existing notification read markers. Checkout does not add a second notification store.
- The project's [Phase 1 database report](PHASE_1_DATABASE_SCHEMA_REPORT.md) documents a flat PHP 100 fee for an order with physical books and describes COD as the planned primary transaction method. Current code did not calculate that fee. The admin settings explicitly say payment processing is not integrated. Checkout therefore supports COD only; it does not offer an online/manual payment flow.

## Workflow implemented

`/checkout` is restricted to active, authenticated customer accounts. It loads the persistent cart, presents the current server-provided item prices and address form, and blocks checkout while any line is unavailable. The cart drawer now links to checkout when all lines are eligible.

Order placement rechecks the authenticated database role, account status, every current listing, its seller eligibility, current price, and stock. It calculates the subtotal using integer cents and adds the documented PHP 100 physical-delivery fee on the server. The client does not submit prices, seller IDs, totals, or status values.

The order, item snapshots, inventory deduction, and deletion of only the cart row IDs included in the transaction are committed atomically. A lock on the customer row serializes concurrent checkout submissions. Once the first request commits and clears its captured cart rows, a concurrent retry cannot create a second order from the same cart. A newly added cart line that was not captured by checkout remains in the cart.

New order items snapshot title, author, condition, format, unit price, seller, and quantity. Inventory is deducted only after the customer places the order, never when checkout is opened. Each line tracks whether its inventory deduction is still committed. If a seller declines a line, its inventory is restored once and the order subtotal/fee/total are recalculated. An approved order cancellation restores only still-committed lines and clears their inventory flags. A second decline/cancellation cannot restore the same stock twice.

Orders containing seller books begin in `awaiting_seller_confirmation`. Sellers can see and decide only their own lines; the API does not expose the customer's full street address to sellers. Sellers must confirm or decline their pending lines before the order advances. A required decline note is saved and delivered to the customer in their existing notification center. Bookify-owned lines are confirmed at placement. Existing staff order and delivery stages remain the operational path after seller decisions.

The only payment option is Cash on Delivery. New orders record payment as `pending`; no payment is represented as processed. After staff marks delivery complete, an administrator or staff member can explicitly record COD collection. Delivery completion does not automatically mark payment as paid. No gateway, card data, or external/manual online payment instructions were added. The proposed 15% commission is not charged to the customer or stored as a settled amount.

Customer order history and detail are now backed by an owner-scoped API; a customer cannot query another customer's order. The dashboard displays order items, snapshots, totals, delivery details, and the payment state. Seller and customer order notifications are derived from their own order/order-item records and retain existing read-state behavior.

## Database migration

Added [2026_11_29_phase9_checkout.sql](../database/migrations/2026_11_29_phase9_checkout.sql). It adds:

- Nullable `orders.payment_method` and `orders.payment_status`. Historical orders remain `NULL` rather than being assigned a made-up payment method/status. New checkout orders set COD and pending explicitly.
- Nullable `order_items.condition_snapshot`, `fulfillment_note`, and `fulfillment_updated_at` for historical-record compatibility and new seller decisions.
- `order_items.inventory_committed`, defaulting to false for historical rows. New orders set it true after a transactional stock deduction.

The migration was tested twice against a disposable schema on the same MariaDB 10.4.32 server and passed. **It was not applied to the project database.** Apply it after the Phase 3 operations and Phase 5 seller ecosystem migrations before enabling checkout or seller order actions.

No customer address table or notification table was added.

## Files changed

- `src/pages/checkout/CheckoutPage.tsx`, `src/pages/checkout/CheckoutPage.css`
- `src/services/checkoutApi.ts`
- `src/pages/dashboard/tabs/OrdersTab.tsx`, `src/pages/dashboard/tabs/OrdersTab.css`
- `src/components/CartDrawer.tsx`, `src/App.tsx`, `src/App.css`
- `src/pages/seller/SellerOrdersPage.tsx`, `src/pages/seller/SellerOrdersPage.css`
- `src/services/sellerOrderApi.ts`
- `src/services/operationsApi.ts`, `src/pages/backoffice/OperationsSections.tsx`
- `backend/controllers/CheckoutController.php`, `backend/controllers/SellerOrderController.php`
- `backend/controllers/OperationsController.php`, `backend/controllers/UserNotificationController.php`
- `backend/utils/checkout_rules.php`
- `database/migrations/2026_11_29_phase9_checkout.sql`
- `tests/php/checkout_rules_test.php`

## Verification and limits

- Production TypeScript/Vite build passed. Vite reported the existing large JavaScript chunk warning.
- Focused ESLint passed for the changed frontend files.
- PHP syntax checks passed for modified controllers, helper, and checkout-rule test.
- Checkout pricing/address helper tests passed.
- Existing standalone PHP and Node tests passed.
- The migration applied twice successfully in a temporary MariaDB schema; the temporary schema was removed afterward.
- Browser-driven desktop/mobile checks and authenticated end-to-end order scenarios were not run in this environment. The live project database migration remains unapplied, so the new endpoints correctly return a migration-required response until it is applied.

Remaining product limitations are intentional: COD is the only supported payment choice, payment collection requires an explicit staff/admin action after delivery, e-books remain excluded from cart checkout, and the documented fee is a flat PHP 100 rather than a location-based courier quote.

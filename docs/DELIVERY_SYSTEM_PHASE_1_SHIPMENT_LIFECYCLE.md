# Bookify Delivery System Phase 1 — Shipment Lifecycle and Status Rules

**Prepared:** 2026-11-30
**Purpose:** Read-only architecture audit and implementation blueprint for Phase 2.
**Scope:** Shipment lifecycle, role permissions, exceptions, COD, schema relationships, and integration points for Bookify's own delivery staff.

## 1. Scope and evidence

The repository and the live `bookify` schema were inspected without changing source files, migrations, records, or configuration. The live schema was queried through read-only `information_schema` and `SELECT` statements. It reports MariaDB `10.4.32-MariaDB` and an active reviewed PSGC edition `2026-3Q` with 43,768 locality rows.

This document separates **verified current behavior** from **recommended future behavior**. There is no shipment implementation in the current schema or application. Bookify-owned drivers are the intended delivery workforce; no third-party courier API is proposed.

## 2. Verified current architecture

### Orders, items, and deliveries

The live database has `orders`, `order_items`, and `deliveries`:

- `orders.status` is an order-level enum: `pending`, `awaiting_seller_confirmation`, `confirmed`, `processing`, `ready_for_dispatch`, `out_for_delivery`, `delivered`, `cancelled`.
- Orders store one recipient and free-form destination snapshot (`recipient_name`, `recipient_phone`, `address_line`, `barangay`, `city`, `province`, `region`, `postal_code`), along with `subtotal`, `delivery_fee`, and `total`.
- Checkout migration columns are present: `payment_method` is nullable `ENUM('cash_on_delivery')`; `payment_status` is nullable `ENUM('pending','paid')`.
- `order_items` has `book_listing_id`, `seller_id`, `listing_source`, purchase snapshots, `fulfillment_status`, `fulfillment_note`, and `inventory_committed`. It has no `shipment_id`, no pickup-location snapshot, and no shipment-level delivery fee.
- `book_listings.fulfillment_location_id` exists, but it is mutable listing state. The order item does not retain the pickup location that was selected at purchase time.
- `deliveries` is one-to-one with an order because `uq_deliveries_order` uniquely indexes `order_id`. Its current statuses are `pending`, `assigned`, `picked_up`, `out_for_delivery`, `delivered`, `failed`, and `cancelled`. It has one `assigned_staff_id`, notes, assignment/delivery timestamps, and no attempt or assignment history table.
- The delivery foreign keys point to `orders.id` and `users.id`. Fulfillment locations reference their seller and canonical Phase 1 locality entities. These relationships exist in the live schema.

The relevant base definitions are in `database/migrations/2026_11_22_phase3_operations.sql`; order-item seller/fulfillment fields are extended in `database/migrations/2026_11_23_phase5_seller_ecosystem.sql` and `database/migrations/2026_11_29_phase9_checkout.sql`. Fulfillment locations and their nullable listing link are in `database/migrations/2026_11_29_phase2_fulfillment_locations.sql`.

### Current checkout, seller decisions, order operations, and COD

- `backend/controllers/CheckoutController.php` accepts COD for authenticated customer accounts. It writes `payment_method='cash_on_delivery'` and `payment_status='pending'` when the order is created. Its transaction inserts the order and item snapshots, deducts inventory, and clears the captured cart rows.
- `backend/utils/checkout_rules.php` currently computes a flat PHP 100 fee once per order containing physical items. Seller decline recalculates the order-level subtotal and that same flat fee. The proposed demonstration zones (₱50 nearby, ₱70 same region, ₱90 other regions, ₱120 inter-island/distant) are not represented by the current helper or live order schema. The current checkout destination is free-form text, so the code cannot safely classify it against PSGC IDs.
- `backend/controllers/SellerOrderController.php` scopes item selection and decisions to the authenticated seller ID. Sellers can confirm or decline their own pending order items. Declines restore inventory inside a transaction guarded by `inventory_committed`, then recalculate order totals. Sellers do not currently manage packaging or pickup status.
- `backend/controllers/OperationsController.php` advances order-level operational states and creates one `deliveries` row when an order reaches `ready_for_dispatch`. Staff/admin can assign and update delivery stages. Delivery status changes update the parent order directly when a delivery becomes `out_for_delivery` or `delivered`.
- The operations transition map allows some regression/reassignment through status changes, such as `assigned -> pending` and `failed -> assigned`. Assignment writes replace the single `assigned_staff_id`; there is no durable assignment history or attempt record. The generic delivery update does not restrict staff to their own assigned delivery.
- COD collection is a separate action from delivery status: `recordCodPayment()` locks the order, requires COD, `orders.status='delivered'`, and `payment_status='pending'`, then changes payment status to `paid` and records an admin audit entry. This is idempotency-guarded for the current single-order collection flow. Shipment delivery itself does not set payment to paid.
- `admin_audit_logs` records operational actions, including the current COD action, but it is not a shipment-specific old/new-state event stream with assignment and delivery-attempt history.

### Roles, access, notifications, and locations

- Live `users.role` is `ENUM('customer','seller','staff','admin')`; there is no distinct delivery-driver role or delivery permission model.
- The operations controller admits both `admin` and `staff` across order and delivery actions. `listDeliveries` returns all deliveries and destination/contact fields, and `updateDelivery` can mutate a delivery without verifying that the actor is its assigned staff member. This is broader than the required assigned-shipment driver access and must be narrowed before exposing a driver workflow.
- `SellerOrderController.php` derives seller identity from the authenticated session and limits seller operations to matching `order_items.seller_id` rows.
- Customer order history and detail are owner-scoped in `CheckoutController.php`, but currently return order and item data without a shipment progress resource.
- `UserNotificationController.php` derives customer notifications from orders/refunds/items and seller notifications from their listings/order items. It currently authorizes customer and seller roles only. `Phase4Controller.php` separately derives admin/staff notifications, including unassigned legacy deliveries, and stores their read state/preferences. It has no shipment transition or driver assignment event feed.
- `fulfillment_locations` contains private street address and pickup contact details, owner type, seller ID, locality entity, optional barangay entity, and active/inactive status. Public catalog responses do not need these fields. New shipment snapshots and APIs must preserve this privacy boundary.
- Phase 1 provides versioned PSGC locality records; the active reviewed dataset is present. Customer order destinations still use text columns, so destination locality identity is not captured at checkout. PSGC alone also does not encode the requested operational meaning of “nearby” or “inter-island/distant”; those rules require explicit reviewed mappings.

### Source references

- Checkout and customer order queries: `backend/controllers/CheckoutController.php` (`placeCustomerOrder`, `listCustomerOrders`, `fetchCustomerOrder`); `backend/utils/checkout_rules.php` (`checkoutDeliveryFeeCents`, address normalization).
- Seller confirmation/decline and stock restoration: `backend/controllers/SellerOrderController.php` (`decideSellerOrderItem`).
- Order/delivery status, COD, and assignment operations: `backend/controllers/OperationsController.php` (`updateOrderStatus`, `recordCodPayment`, `listDeliveries`, `updateDelivery`).
- Current client status types and endpoints: `src/services/operationsApi.ts`, `src/services/sellerOrderApi.ts`, `src/services/checkoutApi.ts`.
- Account-derived notifications: `backend/controllers/UserNotificationController.php`; back-office notifications/preferences: `backend/controllers/Phase4Controller.php`.
- Existing schema: `database/migrations/2026_11_22_phase3_operations.sql`, `database/migrations/2026_11_23_phase5_seller_ecosystem.sql`, `database/migrations/2026_11_29_phase9_checkout.sql`, `database/migrations/2026_11_29_phase1_psgc_locality_foundation.sql`, `database/migrations/2026_11_29_phase2_fulfillment_locations.sql`.

## 3. Canonical shipment lifecycle proposal

The shipment is the delivery unit. The order status remains an aggregate for the customer order. A physical order line belongs to exactly one shipment; digital lines have no shipment. A shipment groups lines by the distinct fulfillment-location record and its owner. Equal street addresses do not merge different seller owners or different location records.

```mermaid
stateDiagram-v2
    [*] --> pending_seller_confirmation: seller-owned order accepted at checkout
    [*] --> seller_confirmed: Bookify-owned order accepted at checkout
    pending_seller_confirmation --> seller_confirmed: all non-declined items decided and at least one remains
    pending_seller_confirmation --> cancelled: all shipment items declined or order cancellation approved
    seller_confirmed --> preparing_package: owner begins packing
    preparing_package --> ready_for_pickup: owner confirms parcel is ready
    ready_for_pickup --> driver_assigned: dispatch assigns active delivery staff
    driver_assigned --> picked_up: assigned staff confirms handoff
    picked_up --> in_transit: parcel leaves pickup/dispatch location
    in_transit --> out_for_delivery: final delivery run begins
    out_for_delivery --> delivered: recipient receives parcel
    picked_up --> delivery_exception: transport/pickup issue recorded
    in_transit --> delivery_exception: transport issue recorded
    out_for_delivery --> delivery_exception: unsuccessful attempt with reason
    delivery_exception --> driver_assigned: approved reattempt/reassignment
    delivery_exception --> return_to_sender: return authorized
    driver_assigned --> cancelled: cancelled before handoff
    ready_for_pickup --> cancelled: cancelled before handoff
    return_to_sender --> returned_to_origin: parcel received back at origin
    delivered --> [*]
    cancelled --> [*]
    returned_to_origin --> [*]
```

### Transition rules

| Current state | Allowed next state | Actor and guard |
| --- | --- | --- |
| `pending_seller_confirmation` | `seller_confirmed`, `cancelled` | Seller confirms/declines item lines. Shipment becomes confirmed when all lines are decided and at least one non-declined physical line remains. If every line is declined, cancel the shipment and remove its delivery fee. |
| `seller_confirmed` | `preparing_package`, `cancelled` | Owning seller or authorized Bookify fulfillment staff starts preparation. Cancellation requires the existing cancellation policy and no pickup handoff. |
| `preparing_package` | `ready_for_pickup`, `cancelled` | Shipment owner confirms readiness. Seller preparation timeout/exception requires a reason and an admin decision; do not silently expire the shipment. |
| `ready_for_pickup` | `driver_assigned`, `cancelled` | Admin/dispatch assigns an eligible active delivery staff account. Cancellation is permitted only before pickup. |
| `driver_assigned` | `picked_up`, `cancelled` | The currently assigned driver confirms pickup. Reassignment changes assignment history and actor; it does not move shipment status backward. Cancel only while the parcel remains at origin. |
| `picked_up` | `in_transit`, `delivery_exception` | Assigned driver records custody/transport. A pickup mismatch is an exception with reason and dispatch review. |
| `in_transit` | `out_for_delivery`, `delivery_exception`, `return_to_sender` | Assigned driver records arrival at delivery route or an exception. Return requires admin/dispatch authorization and a reason. |
| `out_for_delivery` | `delivered`, `delivery_exception`, `return_to_sender` | Assigned driver records recipient handoff or a failed attempt with reason. Never mark delivered merely to clear a queue. |
| `delivery_exception` | `driver_assigned`, `return_to_sender` | Dispatch resolves the exception, records the reason, and either schedules another attempt or authorizes return. Reattempt count/policy must be configured. |
| `return_to_sender` | `returned_to_origin` | Assigned driver/receiving staff records the return handoff. |
| `delivered`, `cancelled`, `returned_to_origin` | none | Terminal. Corrections require an admin-only audited correction event; ordinary actions cannot reopen a terminal shipment. |

State changes are forward-only. Driver reassignment is an assignment event, not a state regression. A failed attempt is recorded in a delivery-attempt record and changes the shipment to `delivery_exception`; the next delivery attempt goes through dispatch assignment and `out_for_delivery`. The system should not add separate “attempt 1/2/3” statuses.

## 4. Shipment grouping and order-level status

At checkout, after locking and revalidating each physical listing, resolve its current active `fulfillment_location_id` and verify the location owner matches the listing source and seller. Group physical lines by:

```text
(order_id, fulfillment_location_id)
```

The location record is the identity boundary. Its `owner_type` and `seller_id` are copied as immutable snapshots. This naturally keeps seller A and seller B separate even if they use the same address, and keeps two pickup locations of one seller separate. Bookify physical items use their assigned Bookify location. E-books receive no shipment.

For seller-owned shipments, create the shipment pending seller confirmation. Preserve current line-level decisions so one seller may decline one item while confirming other items. When all shipment lines are resolved:

- If at least one physical item remains, the shipment proceeds to `seller_confirmed`.
- If no physical items remain, the shipment becomes `cancelled`, its fee becomes zero, and inventory restoration follows the existing `inventory_committed` guard.

Bookify-owned physical shipments can begin at `seller_confirmed`, matching current checkout behavior for Bookify-owned items. The designated Bookify fulfillment operator then owns package preparation.

Derive the order’s coarse status from its items and active shipments in one transaction:

- `awaiting_seller_confirmation` while any seller shipment has unresolved items.
- `confirmed`/`processing` while accepted items are being prepared.
- `ready_for_dispatch` when active shipments are ready for dispatch or assigned before pickup.
- `out_for_delivery` when one or more active shipments are on delivery routes and not all active shipments are terminal.
- `delivered` only when every non-cancelled shipment is delivered.
- `cancelled` when no active shippable items remain and cancellation is approved.

If a shipment is delivered while another is active, the order stays in progress. If declined/cancelled items are removed, recompute item subtotal, shipment fees, aggregate `orders.delivery_fee`, and `orders.total` from remaining payable lines. Keep delivered shipment snapshots and their paid/collected records immutable. A partially cancelled order can still aggregate to delivered when all remaining active shipments are delivered; expose the per-shipment/item history so this does not hide partial cancellation.

## 5. Exception, cancellation, return, and inventory rules

| Event | Recommended handling |
| --- | --- |
| Seller declines one line | Keep existing item-level decline note, restore only that line if `inventory_committed=1`, set the flag to 0 in the same transaction, and recompute that shipment and order. Other seller lines continue. |
| Seller declines every line in a shipment | Cancel that shipment; no driver assignment; fee becomes zero. Do not affect other shipments in the order. |
| Seller cannot prepare on time | Record an exception reason and notify dispatch/customer. Admin/dispatch decides extension or cancellation under a defined service window; do not automatically decline or restore inventory without that decision. |
| Pickup fails | Keep shipment before `picked_up`, record attempt/reason, and allow dispatch to reschedule/reassign. A parcel not handed off remains at the pickup location. |
| Customer unavailable / delivery fails | Record a delivery attempt, outcome, reason, time, and next attempt date if known. Move to `delivery_exception`; dispatch chooses a bounded reattempt or return. |
| Driver unavailable | Close the current assignment and add a new assignment row; retain the assignment history and shipment state. |
| Cancel before pickup | Require the established cancellation authority, cancel shipment/items as applicable, release inventory exactly once, and recalculate the remaining order total. |
| Cancel after pickup | Do not mark a physical parcel simply `cancelled`. Dispatch authorizes `return_to_sender`; stock is not restored to saleable inventory until the return is received, inspected, and explicitly restocked. |
| Return received | Record returned-to-origin event and condition. Admin/authorized inventory staff decides restock, damage, or disposal; inventory write is separately idempotent and audited. |

Every inventory restore/decrement must be protected by a row lock and state/flag condition. The fulfillment event, item flag change, stock mutation, fee recalculation, and order aggregate update belong in one InnoDB transaction. Use conditional updates and affected-row checks so retrying a request cannot double restore inventory.

## 6. Role-permission matrix

| Action | Customer | Seller | Assigned delivery staff | Admin / dispatch |
| --- | --- | --- | --- | --- |
| Read order/shipment progress | Own orders only | Own shipment items only | Assigned shipments only | All operational shipments |
| Read destination/contact details | Own shipment | Only the minimum needed by current seller flow; no full street address by default | Assigned shipment only | Operational need, audited |
| Read private pickup address/contact | No | Own location/shipment only | Assigned pickup only | Dispatch/exception need, audited |
| Confirm/decline seller items | No | Own pending lines only | No | Admin override only with reason and audit |
| Start package preparation / ready for pickup | No | Own shipment | No | Bookify fulfillment staff/admin for Bookify shipments |
| Assign/reassign driver | No | No | No | Yes; active eligible staff only |
| Pickup / transit / attempt / delivered | No | No | Assigned shipment only | Exceptional correction/override only |
| Record COD collection | View status only | No | Assigned driver under collection policy | Review/override and reconciliation |
| Remit/reconcile COD | No | No | Submit own remittance | Verify, reconcile, record discrepancy |
| Correct terminal status | No | No | No | Admin-only correction with reason and immutable audit event |

The current `staff` role is too broad to serve as driver authorization by itself. Before driver endpoints ship, add an explicit delivery-staff capability or dedicated role and verify it server-side. Admin/dispatch endpoints should remain separately guarded. Every driver list/detail/action query must include the authenticated actor’s active assignment, not rely on frontend filtering.

## 7. Separate COD lifecycle

Delivery state and money state must remain separate. A delivered shipment only records physical completion. It cannot create or imply a payment collection.

Recommended shipment COD lifecycle:

```mermaid
stateDiagram-v2
    [*] --> awaiting_collection: COD obligation created for shipment
    awaiting_collection --> collected_pending_remittance: assigned driver records amount and collection evidence
    awaiting_collection --> discrepancy: short payment, no payment, or refusal
    collected_pending_remittance --> remitted_to_bookify: driver cash handoff is recorded
    collected_pending_remittance --> discrepancy: amount/remittance mismatch
    remitted_to_bookify --> reconciled: authorized admin verifies ledger and deposit
    discrepancy --> reconciled: authorized review records resolution
    reconciled --> [*]
```

Store the expected amount per shipment from its remaining item totals plus that shipment’s fee. Capture actual collected amount, collector, collection time, shipment, actor, reference/evidence metadata, and any discrepancy reason. Store remittance batches and their shipment collection allocations so a multi-shipment order can be reconciled without marking unrelated shipments paid. Do not store card/bank secrets or image contents in logs.

For order-level compatibility, keep `orders.payment_status` as a derived summary: `paid` only when all non-cancelled COD shipment obligations are fully collected; otherwise `pending`. A separate remittance/reconciliation state remains necessary because customer payment collection and cash handoff to Bookify are different events. Whether an order is partially paid must be represented by its shipment collection ledger, not inferred from the coarse order enum.

The current collection action allows admin/staff to set an entire order paid only after `orders.status='delivered'`. Phase 2 should migrate collection to assigned-driver, shipment-scoped, idempotent records while retaining admin review and the existing `admin_audit_logs` trail. Historical `orders.payment_status` values must not be fabricated or rewritten.

## 8. Recommended data model and migration relationships

The following is a logical design recommendation, not executed SQL.

### `order_shipments`

One row per new order and distinct physical fulfillment location.

- `id BIGINT UNSIGNED` primary key.
- `order_id BIGINT UNSIGNED NOT NULL` → `orders.id`.
- `fulfillment_location_id BIGINT UNSIGNED` → `fulfillment_locations.id`; retain as provenance and restrict deletion. If policy later permits location deletion, the immutable snapshot must survive and the nullable FK behavior must be chosen explicitly.
- `owner_type ENUM('seller','bookify')`, `owner_user_id INT UNSIGNED NULL` → `users.id` for seller ownership; Bookify owner is null. Enforce seller/bookify owner pairing and validate it against the referenced fulfillment location.
- Pickup snapshot: location label, street address, postal code, locality entity/PSGC code, locality labels, optional barangay code/label, pickup contact name/number. Restrict access by role.
- Destination snapshot: recipient name/phone, address line, postal code, canonical locality/PSGC identifiers and display labels. Snapshot from the order at shipment creation; retain unchanged for history.
- `delivery_zone`, `zone_rule_version`, `delivery_fee`, and fee-calculation timestamp/source. These fields must only be written by backend zone rules.
- Shipment `status`, `status_updated_at`, `created_at`, `updated_at`.
- Indexes: `(order_id,status)`, `(fulfillment_location_id)`, `(owner_type,owner_user_id,status)`, `(status,created_at)`, and `(current_driver_id,status)` if a current-assignment shortcut is kept.
- Unique logical grouping: `(order_id, fulfillment_location_id)`. This does not merge distinct location records that share an address.

### `order_items` link

Add nullable `shipment_id BIGINT UNSIGNED` → `order_shipments.id`, indexed. New physical items must link to exactly one shipment. E-books and historical rows may remain `NULL`. Keep `book_listing_id`, `seller_id`, and purchase snapshots unchanged. The checkout transaction validates that the line’s current active listing location, listing source, and seller owner match the new shipment before commit.

Because historical physical order lines may have no reliable pickup snapshot, do not backfill them from today’s mutable listing location. Preserve their current `deliveries` record and order/item history. A composite `(shipment_id, order_id)` foreign key can prevent cross-order item linking if the parent has a matching unique key; otherwise enforce the same invariant in a locked transaction and test it.

### Event, assignment, attempt, and COD records

| Table | Purpose and key relationship |
| --- | --- |
| `shipment_status_events` | Append-only `shipment_id`, `order_id`, from/to state, actor user/role, event time, reason, and request/idempotency key. FK to shipment/order/user; index by shipment/time and actor/time. |
| `shipment_assignments` | Assignment history with shipment, delivery staff user, assigning admin, assigned/released timestamps, status, reassignment reason. Keep one active assignment by transactionally closing the prior row before inserting the next. |
| `shipment_delivery_attempts` | Attempt number/time, assigned actor, outcome, reason, next attempt time, and optional controlled proof metadata. Never place personal data or raw media in logs. |
| `shipment_cod_collections` | One or more actual collection events per shipment with expected/collected amount, collector, timestamp, state, discrepancy reason, and unique idempotency reference. |
| `cod_remittance_batches` / allocation table | Bookify cash handoff and reconciliation. A batch can allocate multiple shipment collections, with immutable amount per allocation and reviewer/audit details. |

Use InnoDB transactions and `SELECT ... FOR UPDATE` for transitions that touch order, items, shipment, assignment, inventory, fee, or COD state. The event row and current status update must commit together. A unique idempotency key or guarded current-state update prevents duplicate requests from creating repeated events or collections.

### Legacy `deliveries` compatibility

Keep the existing `deliveries` table and rows intact. Its unique order constraint cannot support multiple shipments. For new orders, use `order_shipments` and the shipment APIs; for historical orders, keep reading their legacy order-level delivery. Do not remove the unique constraint or reinterpret old `deliveries.id` values during the initial shipment rollout. A later migration may retire legacy writes after old orders age out, with a separate compatibility and retention review.

## 9. Delivery zone and fee integration

Current checkout uses one flat PHP 100 fee per physical order; it has no destination locality IDs and no shipment-level origin snapshot. To implement the previously proposed demonstration rates safely:

1. At checkout, resolve the destination from a selected active reviewed PSGC locality, not city/province text. Preserve locality IDs, edition/code, and names on the order/shipment snapshot.
2. Resolve each pickup origin from the active fulfillment location and capture its locality hierarchy at purchase time.
3. Apply explicit reviewed rules: nearby/same city ₱50; same region ₱70; other regions ₱90; inter-island/distant ₱120. Store the rule version and per-shipment result.
4. Define “nearby” and “inter-island/distant” through an explicit locality mapping/configuration maintained by authorized administrators. PSGC names or code prefixes alone do not establish travel distance or island shipping class.
5. Block checkout with a clear validation response when an origin/destination or mapping is absent. Do not guess a fee.
6. Compute each shipment fee on the backend and set `orders.delivery_fee = SUM(active order_shipments.delivery_fee)` in the same transaction. Derive `orders.total = remaining item subtotal + aggregate delivery fee` after seller decline/cancellation.

The rate values remain demonstration figures, not courier quotations. The seller commission calculation remains separate from delivery fees.

## 10. Integration work required for Phase 2

1. **Migration:** Add the shipment, event, assignment, attempt, and COD tables; add nullable `order_items.shipment_id`; add locality snapshots/selection prerequisites for destinations. Do not backfill old shipments from mutable listings.
2. **Checkout:** Within its existing order transaction, validate each physical listing’s current fulfillment location, group by location ID, write immutable pickup/destination snapshots, link each physical line to its shipment, calculate per-shipment fee, and set order aggregates. Do not trust browser totals or fee fields.
3. **Seller orders:** Preserve seller-scoped item confirmation/decline and inventory flags. Add shipment-scoped `preparing_package` and `ready_for_pickup` actions that verify all linked items belong to that seller/location. Provide only the order/customer information operationally needed.
4. **Dispatch and delivery staff:** Add admin assignment/reassignment controls and a driver view limited by server-side active assignment. Record pickup, transit, attempts, delivery, exceptions, and returns through a shared transition service, not direct status writes.
5. **Customers:** Extend owner-scoped order details with shipment progress, destination delivery info, per-shipment fee/COD summary, and attempt messages safe for the customer. Customer actions remain read-only for shipment/payment status.
6. **COD/reconciliation:** Replace the single order-wide collection update for new shipment orders with per-shipment collection and remittance records. Keep historical orders on their existing payment flow until explicitly migrated or aged out.
7. **Notifications:** Emit account-scoped updates from committed shipment events. Customers receive own-order progress; sellers receive only events for their location’s shipments; drivers receive assignment/reassignment updates. Reuse the existing notification surfaces and read-state conventions, with role authorization added server-side.
8. **Audit/operations:** Every event records actor, role, old/new state, reason, timestamp, and order/shipment IDs. Admin correction requires a reason and must leave the original event history intact.

## 11. Risks, unresolved decisions, and rollout gates

- **Destination canonicalization:** Checkout currently stores text fields. Choose the locality picker and preserve existing free-form fields for historical orders. Define behavior for new localities absent from the active reviewed PSGC edition.
- **Zone mapping:** Name exact locality sets for “nearby” and “inter-island/distant,” who reviews changes, and how a mapping version is retained. Do not infer island distance from a city string.
- **Attempt policy:** Decide the retry count, retry interval, customer contact procedure, and who pays an extra attempt (if anyone) before enabling delivery exceptions.
- **Preparation SLA:** Define how long sellers have to prepare and who can extend/cancel. No automatic status transition should happen without a published rule.
- **Cancellation cutoff:** Define who can cancel after seller confirmation and before pickup, and how customer-requested cancellation interacts with an active driver assignment.
- **Return and restock:** Decide inspection authority, damaged-item disposition, and when returned inventory becomes saleable. A delivered/returned shipment must never silently restore stock.
- **COD evidence and custody:** Define accepted evidence, driver cash limits, remittance frequency, discrepancy handling, and separation of collector/reviewer duties. The current order-level `pending/paid` fields cannot represent partial collection or remittance.
- **Driver authorization:** Decide whether to add a dedicated `delivery_staff` role or an explicit capability linked to staff accounts. Restrict current broad staff delivery access before driver screens launch.
- **Historical orders:** Keep old deliveries as legacy records. No safe pickup-location inference exists for historical lines whose listing location may have changed or been absent.
- **Shipment amendments:** Define whether a customer destination can change after checkout. Recommended default: no; an authorized correction creates an auditable snapshot revision before pickup and is blocked after pickup.
- **Concurrent requests:** Lock order and affected shipment/item rows in a stable order; reject stale client transitions with HTTP 409 and refresh state.

### Recommended delivery implementation phases

1. Additive schema, checkout snapshots/grouping, server transition service, status-event audit, and compatibility reads.
2. Seller package preparation, admin dispatch, assigned-driver workflow, customer tracking, and account-scoped notifications.
3. Shipment-level COD collection, remittance batches, reconciliation/discrepancy review, and operational reporting.
4. Retire legacy delivery writes only after historical-order compatibility, retention, and audit requirements are reviewed.

## 12. Audit conclusion

The live foundation contains orders, order items, a single-delivery-per-order workflow, Phase 1 PSGC locality data, Phase 2 fulfillment locations, and COD fields. It does not contain shipment records, shipment status history, assignment history, delivery attempts, shipment-level fees, or shipment-level COD reconciliation. The current operations endpoint grants all active staff broad delivery visibility and update access, so assigned-driver authorization is a required security gate.

The blueprint preserves existing order and seller line behavior, adds shipment granularity for new physical orders, retains legacy delivery records, and makes all lifecycle and payment transitions explicit and auditable. No application behavior or database structure was changed for this planning phase.

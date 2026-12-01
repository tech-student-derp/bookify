# Bookify Delivery System — Phase 2.5 Migration Guide

## Phase 2.5B: Shipment and locality foundation

**Status: Drafted and validated on an isolated MariaDB 10.4.32 instance; not executed against the live database.** Static and disposable-instance results do not establish the live schema state.

### Review correction

The pre-deployment review added destination-revision CHECK constraints that keep locality and ruleset identifiers unbound while a revision is pending, rejected, or withdrawn, and require those bindings to remain present for approved and superseded revision history. The text address snapshots remain available throughout the request and review lifecycle. These row checks do not enforce immutable rows, pickup timing, authorization, or the required per-shipment fee set; those remain application transaction and access-control responsibilities.

The same review also made the active-slot CHECK predicates explicitly test `active_slot IS NOT NULL` before comparing it with `1`. MariaDB CHECK constraints accept an `UNKNOWN` result, so a nullable-slot equality without that guard did not reject an `active`/`approved` status paired with a NULL slot.

### Disposable validation

Both migrations executed in order after loading `database/bookify.sql` and the repository prerequisite migrations for Phases 2, 3, 4, 5, Phase 1 PSGC, Phase 2 fulfillment locations, and Phase 9 checkout into a fresh MariaDB 10.4.32 datadir on a separate local port. The live Bookify service/database was not used. Constraint probes confirmed that a shipment-v1 e-book with NULL `shipment_id` and a pending unbound destination revision are accepted; zero fees, active rulesets with NULL `active_slot`, pending revisions carrying locality/ruleset IDs, shipment-v1 physical items without a shipment, mismatched checkout key/hash pairs, and approved revisions with NULL active slots are rejected. A Bookify-owned physical item linked to a Bookify shipment passed the nullable composite owner FK case; linking a seller item to that shipment was rejected by the composite source FK.

The rate FK was confirmed to validate the exact `(ruleset, zone, fee)` row. It does not classify locality pairs, require the ruleset to be active/approved, or prove that a locality-pair override was applied. Those decisions remain server-side transactional validation, as this migration batch does not implement pricing logic.

### Files and execution order

1. `database/migrations/2026_11_30_phase2_5b_1_zone_rules.sql` — ruleset versions, immutable rule audit, zone rates, and directional locality-pair overrides.
2. `database/migrations/2026_11_30_phase2_5b_2_shipments_and_destinations.sql` — additive order/item model markers and composite keys; shipment snapshots and item links; destination revisions, revision events, and per-shipment revision fee records.

Apply only after a full backup and preflight has confirmed the prerequisites below. The migrations are ordered by their FK dependencies and are intended to be run once. Their `IF NOT EXISTS` clauses do not detect or repair an existing object with a wrong definition. Do not re-run against a partially applied schema without inspecting every object and preparing a forward repair.

### Preconditions

- The Phase 1 PSGC foundation, Phase 2 fulfillment locations, Phase 3 orders/items/deliveries, and Phase 5 seller ecosystem migrations are present and match repository definitions. Phase 9 checkout fields are not referenced by these migrations and are not a DDL prerequisite.
- `orders.id` and `order_items.id/order_id` are `BIGINT UNSIGNED`; `orders.customer_id`, `users.id`, listing/seller IDs are `INT UNSIGNED`; fulfillment/locality IDs are `BIGINT UNSIGNED`.
- `orders` contains destination, subtotal/fee/total, recipient, and customer fields; `order_items` contains `listing_source`, `seller_id`, and non-null `format_snapshot ENUM('Physical','E-book')`; `fulfillment_locations.owner_type ENUM('seller','bookify')`, `seller_id`, and location IDs match the SQL.
- Phase 1 provides `psgc_dataset_versions`, `locality_versions` and unique `(dataset_version_id,entity_id)`. Phase 2 provides `fulfillment_locations`.
- There is an authorized administrator process for later creating/reviewing/approving/activating a ruleset. This migration does not seed an active ruleset, locality overrides, or rate rows; it inserts no application/test records.
- Take a restorable backup. Confirm there are no name collisions and inspect existing columns, indexes, constraints, and foreign keys with `SHOW CREATE TABLE` and `information_schema` before applying.

### Schema changes

`2026_11_30_phase2_5b_1_zone_rules.sql` adds:

- `delivery_zone_rule_sets` and `delivery_zone_rule_set_events`.
- `delivery_zone_rates` with a composite rate key and positive-fee CHECK.
- `delivery_zone_pair_overrides`, edition-scoped and directional, limited to the reviewed `inter_island_distant` class.

`2026_11_30_phase2_5b_2_shipments_and_destinations.sql` alters:

- `orders`: adds `fulfillment_model` with legacy default, checkout idempotency key/hash, and composite unique keys needed by child FKs.
- `order_items`: adds nullable `shipment_id` and a legacy-defaulted model snapshot; adds composite parent keys and indexes, shipment FKs, and row checks. Existing physical rows remain legacy with `shipment_id=NULL`.
- `fulfillment_locations`: adds unique `(id,owner_type)`, `(id,seller_id)`, `(id,locality_entity_id)`, and `(id,barangay_entity_id)` parent keys; no location values change. The latter two bind a shipment's canonical pickup locality snapshot to the selected location row.

It creates `order_shipments`, `order_destination_revisions`, `order_destination_revision_events`, and `shipment_destination_revision_fees`. `order_shipments` also exposes `(id,order_id,psgc_dataset_version_id,pickup_locality_entity_id)` so a revision fee must reference that shipment's actual pickup locality in the same edition. No existing order/item/delivery rows are converted or backfilled. `deliveries` and its unique order constraint remain untouched.

### Pricing and locality behavior

The schema can store the approved ordered-route classification and fee: same locality `nearby` ₱50; explicit reviewed directional override `inter_island_distant` ₱120; same region ₱70; otherwise cross-region ₱90. No locality-name guessing or fallback is represented. No rates are seeded because rulesets must be bound to a reviewed PSGC dataset and explicitly reviewed/approved/activated; the ruleset table accepts versioned values. This batch does not implement the checkout classifier or admin UI. Until those rows and server-side checks exist, checkout must not use these tables to price an order.

### Foreign-key order and behavior

1. Existing Phase 1/2 parent tables and their keys are prerequisites.
2. Create rulesets before ruleset events, rates, and pair overrides.
3. Add order, item, and location composite unique parent keys.
4. Create `order_shipments` after rules/rates and locality/location parents.
5. Add `order_items` shipment FKs after the shipment parent exists.
6. Create destination revisions, then revision events, then shipment revision fee rows.

Every new FK specifies `ON DELETE` and `ON UPDATE`; shipment/order/location/locality/ruleset/history relationships use `RESTRICT`. The only `SET NULL` in this batch is the revision event actor FK, which has an event role/name snapshot. No cascading deletion is added. Composite FK columns use the repository's verified integer width/sign; the zone enum is identical in rates, shipments and revision fees.

### Verification queries (read-only)

After applying in an approved environment, inspect definitions and keys:

```sql
SHOW CREATE TABLE delivery_zone_rule_sets;
SHOW CREATE TABLE delivery_zone_rates;
SHOW CREATE TABLE delivery_zone_pair_overrides;
SHOW CREATE TABLE order_shipments;
SHOW CREATE TABLE order_destination_revisions;
SHOW CREATE TABLE order_destination_revision_events;
SHOW CREATE TABLE shipment_destination_revision_fees;
SHOW CREATE TABLE orders;
SHOW CREATE TABLE order_items;
SHOW CREATE TABLE fulfillment_locations;

SELECT TABLE_NAME, ENGINE, TABLE_COLLATION
FROM information_schema.TABLES
WHERE TABLE_SCHEMA = DATABASE()
  AND TABLE_NAME IN (
    'delivery_zone_rule_sets','delivery_zone_rule_set_events',
    'delivery_zone_rates','delivery_zone_pair_overrides','order_shipments',
    'order_destination_revisions','order_destination_revision_events',
    'shipment_destination_revision_fees'
  )
ORDER BY TABLE_NAME;

SELECT TABLE_NAME, COLUMN_NAME, COLUMN_TYPE, IS_NULLABLE, COLUMN_DEFAULT
FROM information_schema.COLUMNS
WHERE TABLE_SCHEMA = DATABASE()
  AND TABLE_NAME IN ('orders','order_items','fulfillment_locations','order_shipments')
ORDER BY TABLE_NAME, ORDINAL_POSITION;

SELECT TABLE_NAME, INDEX_NAME, NON_UNIQUE, SEQ_IN_INDEX, COLUMN_NAME
FROM information_schema.STATISTICS
WHERE TABLE_SCHEMA = DATABASE()
  AND TABLE_NAME IN ('orders','order_items','fulfillment_locations','order_shipments',
    'delivery_zone_rule_sets','delivery_zone_rates','delivery_zone_pair_overrides',
    'order_destination_revisions','order_destination_revision_events',
    'shipment_destination_revision_fees')
ORDER BY TABLE_NAME, INDEX_NAME, SEQ_IN_INDEX;

SELECT TABLE_NAME, CONSTRAINT_NAME, COLUMN_NAME, REFERENCED_TABLE_NAME,
       REFERENCED_COLUMN_NAME, POSITION_IN_UNIQUE_CONSTRAINT
FROM information_schema.KEY_COLUMN_USAGE
WHERE CONSTRAINT_SCHEMA = DATABASE()
  AND REFERENCED_TABLE_NAME IS NOT NULL
  AND TABLE_NAME IN ('order_shipments','order_items','delivery_zone_pair_overrides',
    'order_destination_revisions','order_destination_revision_events',
    'shipment_destination_revision_fees')
ORDER BY TABLE_NAME, CONSTRAINT_NAME, ORDINAL_POSITION;
```

Do not compare row counts expecting new shipment records: this migration intentionally inserts no data. Verify every existing order has `fulfillment_model='legacy_single_delivery'`, every historical order item has `fulfillment_model_snapshot='legacy_single_delivery'` and `shipment_id IS NULL`, and all existing `deliveries` rows remain unchanged using pre/post backup comparisons.

### Rollback and limitations

MariaDB DDL implicitly commits, so these two files are not one transaction and have no safe automatic down migration. Do not drop shipment tables after any shipment/event rows exist. Recovery is restore from backup or reviewed forward repair. Existing cascade FKs on legacy `orders`/`order_items`/`deliveries` are not modified; new historical relations do not cascade.

This batch does not add seller lifecycle, assignment, shipment status, attempt/exception, COD, remittance, reconciliation, or refund tables; those are later batches. It also does not add the order aggregate status/payment enum values. Locality level/active-state/parent consistency, current reviewed dataset checks, complete four-rate ruleset validation, route-precedence calculation, active rule immutability, and destination-fee/order aggregate equality need server-side transactional enforcement. MariaDB CHECK constraints are row-local and cannot establish these cross-row facts. No UI/API behavior changes here.

Before live deployment, run an independent read-only live preflight and compare the postconditions. The Phase 2.5B drafts were executed only on a disposable MariaDB 10.4.32 instance; they have not been executed against the live database.

## Phase 2.5C: Driver capabilities, assignments, and shipment operations

**Status: Drafted and validated in order on an isolated MariaDB 10.4.32 instance containing the repository prerequisites and both Phase 2.5B drafts. Not executed against the live database.** Disposable constraint probes used test rows only in that isolated schema.

### Files and execution order

1. `database/migrations/2026_11_30_phase2_5c_1_staff_capabilities.sql`
2. `database/migrations/2026_11_30_phase2_5c_2_assignments_and_status_history.sql`
3. `database/migrations/2026_11_30_phase2_5c_3_attempts_and_exceptions.sql`

Apply Phase 2.5B.1 and B.2 first. Apply each C file once, in the order above, after verifying the Phase 1/2/3/5 prerequisites and Phase 2.5B objects. These are additive DDL drafts; `CREATE TABLE IF NOT EXISTS` does not validate a partially existing table's definition, and MariaDB DDL commits implicitly. Use backup, structural preflight, and forward-repair planning.

### Objects and relationships

The approved Phase 2.1 name `delivery_staff_capabilities` is used for the capability grant rows requested as delivery staff accounts. Its `(user_id, capability)` primary key stores independent `delivery_driver`, `cash_handler`, and `delivery_dispatcher` grants, allowing one staff user to hold multiple grants. `delivery_staff_capability_events` records administrator, capability, event, prior/new grant state, reason, request key, and time. Revocation changes a grant to inactive; it does not delete it.

`shipment_assignments` points to `order_shipments`, a driver user, and the exact `delivery_driver` grant tuple. It retains assignment rows after closure, records the assigning/closing/handoff actors and timestamps, and uses unique `(shipment_id, active_slot)` with a CHECK to allow at most one current assignment. `shipment_assignment_events` preserves assignment, closure, and custody handoff events. `shipment_status_history` references the exact `(shipment_id, order_id)` tuple and stores both statuses, actor snapshots, and a unique idempotency key.

`shipment_delivery_attempts` references a shipment and, when assigned, the exact assignment/shipment/recorded-driver tuple. Only failed pickup attempts may omit an assignment. Attempt type/outcome values are constrained by ENUM; retry and attempt-number indexes support operations queues. `shipment_exceptions` references a shipment and optional attempt from that same shipment. It includes requested severity and responsible-user fields; each `shipment_exception_history` row snapshots category, severity, description, resolution, status, and responsibility along with actor snapshots, reason, time, and a unique request key. This preserves prior exception details when the current summary changes.

The exception severity labels are `low`, `normal`, `high`, and `critical`, defaulting to `normal`. This is the concrete taxonomy used by this draft; adjust it before deployment if Bookify adopts another approved severity vocabulary.

### Existing-table changes and foreign keys

No existing table is altered. Phase 2.5B already provides the required `order_shipments(id,order_id)` and `(id,owner_user_id)` parent keys. The only new parent composites are in `shipment_assignments` (`(id,shipment_id)` and `(id,shipment_id,driver_user_id)`) and `shipment_delivery_attempts` (`(id,shipment_id)`). All shipment, assignment, grant, and event relationships use `RESTRICT`, except actor references explicitly using `SET NULL` where immutable role/name event snapshots preserve the audit display. No cascade delete is added.

**Known prerequisite gap:** Phase 2.1 also proposes linking a `seller_account_deactivated` exception to the exact `seller_profile_status_events` row and shipment owner. That parent table is not created by Phase 2.5B and is absent from the repository prerequisite migrations used for this validation. To keep this batch executable without inventing that parent, the C draft stores `related_seller_user_id` and verifies it against the shipment's `(id, owner_user_id)`; it does not store or FK a seller status-event ID. Add that event link only after the separately approved seller-lifecycle migration exists. Until then, the application must verify the deactivation event before creating that exception category, and the seller-event linkage remains a schema follow-up.

### Enforcement boundary

The database restricts capability names, assignment driver markers, assignment uniqueness, assignment/shipment/driver matching, attempt outcomes and numbering, exception/status enums, and required request-key uniqueness. It does not verify that a target `users.role` is `staff`, that an administrator or dispatcher is authorized to assign, that a grant is currently active when a new assignment is written, or that a status edge is allowed by the lifecycle. Revocation must transactionally close/reassign active driver work before inactivating the grant; the DDL does not perform that multi-row workflow. A database probe confirmed that a customer can be given a capability row and that an arbitrary pair of valid shipment statuses can be recorded. Server-side authorization and lifecycle validation are mandatory.

The DDL rejects a repeated active assignment, non-driver capability marker, assignment/driver mismatch on an attempt, an unassigned delivery attempt, a no-op status event, invalid capability event transitions, zero attempt numbers, and resolved exceptions without resolution fields. System status events use a NULL actor with the `system` role snapshot; actor snapshots remain intact if the actor FK is later set NULL. ENUMs restrict the allowed status/outcome vocabulary but do not implement the full state machine. History tables are append-oriented by application policy and database privileges; no trigger is added to prohibit direct UPDATE/DELETE.

### Disposable validation results

On the isolated XAMPP-bundled MariaDB `10.4.32-MariaDB` instance, I loaded `database/bookify.sql`, the applicable Phase 2/3/4/5 prerequisites, Phase 1 PSGC, Phase 2 fulfillment locations, Phase 9 checkout, then both Phase 2.5B files and all three Phase 2.5C files. All files executed in order without DDL errors; all eight C tables were present afterward. Constraint probes used only disposable records.

Confirmed passes: one user held driver plus dispatcher grants; a staff driver assignment, assignment event, initial system status event, assigned attempt, and exception/history rows were accepted; an unassigned failed pickup attempt was accepted; ending an assignment before revoking its capability retained the assignment and assignment events.

Confirmed rejections included duplicate active assignment (`ERROR 1062`), non-driver assignment capability (`ERROR 4025`), invalid capability event, no-op status event, unassigned delivery attempt, wrong recorded driver (`ERROR 1452`), zero attempt number, deactivation exception without its seller reference, resolution without resolution details, wrong seller owner (`ERROR 1452`), and malformed exception opening event (`ERROR 4025`).

The probe also confirmed expected application boundaries: the database alone accepted a customer capability row and a lifecycle edge between two allowed ENUM values. The customer capability probe row was removed from the disposable schema; no live account was involved.

### Verification queries

```sql
SHOW CREATE TABLE delivery_staff_capabilities;
SHOW CREATE TABLE delivery_staff_capability_events;
SHOW CREATE TABLE shipment_assignments;
SHOW CREATE TABLE shipment_assignment_events;
SHOW CREATE TABLE shipment_status_history;
SHOW CREATE TABLE shipment_delivery_attempts;
SHOW CREATE TABLE shipment_exceptions;
SHOW CREATE TABLE shipment_exception_history;

SELECT TABLE_NAME, ENGINE
FROM information_schema.TABLES
WHERE TABLE_SCHEMA = DATABASE()
  AND TABLE_NAME IN (
    'delivery_staff_capabilities','delivery_staff_capability_events',
    'shipment_assignments','shipment_assignment_events','shipment_status_history',
    'shipment_delivery_attempts','shipment_exceptions','shipment_exception_history'
  )
ORDER BY TABLE_NAME;

SELECT TABLE_NAME, CONSTRAINT_NAME, COLUMN_NAME, REFERENCED_TABLE_NAME,
       REFERENCED_COLUMN_NAME, POSITION_IN_UNIQUE_CONSTRAINT
FROM information_schema.KEY_COLUMN_USAGE
WHERE CONSTRAINT_SCHEMA = DATABASE()
  AND REFERENCED_TABLE_NAME IS NOT NULL
  AND TABLE_NAME IN (
    'delivery_staff_capabilities','delivery_staff_capability_events',
    'shipment_assignments','shipment_assignment_events','shipment_status_history',
    'shipment_delivery_attempts','shipment_exceptions','shipment_exception_history'
  )
ORDER BY TABLE_NAME, CONSTRAINT_NAME, ORDINAL_POSITION;
```

### Rollback and remaining requirements

Do not drop these tables after operational rows exist. Recovery is a verified backup restore or reviewed forward repair. Before operational use, implement the server-side role/capability checks, active-grant and active-account checks, assignment/revocation transaction, permitted shipment transition graph, and append-only write controls. Resolve the missing seller status-event parent/link before relying on `seller_account_deactivated` exceptions as database-verified evidence. No application source, live schema, or live records were changed for this phase.

## Phase 2.5D — COD, remittance, reconciliation, and refund foundation

Drafted additive migrations for MariaDB 10.4.32. Apply after all Phase 2.5B and 2.5C migrations, in this exact order:

1. `2026_11_30_phase2_5d_1_cod_accounts_and_adjustments.sql`
2. `2026_11_30_phase2_5d_2_collection_and_remittance.sql`
3. `2026_11_30_phase2_5d_3_refund_obligations.sql`
4. `2026_11_30_phase2_5d_4_immutable_ledgers.sql`

The first migration also creates `order_item_fulfillment_events`, which Phase 2.1 requires as the immutable parent for seller-decline due adjustments but Phase 2.5B/C did not create. It adds the shipment currency composite key to `order_shipments`. This does not backfill existing fulfillment events or infer shipment history.

### Tables and integrity links added

- COD account and due-adjustment ledger: `shipment_cod_accounts`, `shipment_cod_adjustments`, and `shipment_cod_adjustment_events`.
- Explicit shipment cash-handler assignments and append-only history: `shipment_cod_cash_handler_assignments` and `shipment_cod_cash_handler_assignment_events`.
- Immutable collection and paid-component basis: `shipment_cod_collection_events` and `shipment_cod_collection_allocations`.
- Driver remittance and per-collection allocation: `cod_remittance_batches` and `cod_remittance_allocations`.
- Explicit discrepancy case and history, plus batch reconciliation: `shipment_cod_discrepancy_cases`, `shipment_cod_discrepancy_events`, and `cod_reconciliation_events`.
- Shipment refund obligations, exact book-price/delivery-fee components, approval history, and actual issue history: `shipment_cod_refund_requests`, `shipment_cod_refund_components`, `shipment_cod_refund_request_events`, and `shipment_cod_refund_events`.
- Legacy `refund_requests` receives nullable `requested_amount` and `currency` plus the unique `(id, order_id, customer_id)` parent key. Existing rows remain NULL; no legacy financial values are inferred.

Composite foreign keys tie records to the same shipment, order, assignment, liable driver, staff capability, customer request, exact refund component, and currency. Financial and lifecycle parents use restrictive deletion. Append-only event and allocation tables have MariaDB triggers that reject UPDATE and DELETE. The `orders.payment_status` enum remains its existing `pending|paid`; new guards prevent shipment-v1 COD orders from being inserted as paid or transitioned to paid until shipment accounts, collection, remittance, discrepancy, and approved-refund checks are clear. Legacy order behavior remains unchanged.

### Database-enforced transaction guards

The trigger migration serializes collection inserts on the COD account, rejects collection totals above the account's current due, serializes remittance allocations on the collection event, and rejects active remittance allocations above collected cash. Allocations freeze once a `batch_submitted` reconciliation event exists. Refund component approval and obligation approval are serialized on the COD account and checked against exact collection component allocations, the approved due-reduction adjustment, the approved customer request, and component totals. Refund issue inserts are checked against both the component approval and actual paid basis. These checks rely on the operation running in one InnoDB transaction and the account/component summaries being updated within that transaction.

The payment guard blocks settlement when any shipment lacks a reconciled COD account, retained collections do not equal current due, collection cash remains unallocated, a linked batch is not reconciled, a discrepancy is open, or an approved refund remains outstanding. It does not mark payments paid automatically.

### Policy gates intentionally left closed

- Doorstep `partial` collection is rejected by a CHECK constraint. This does not choose a partial-collection policy.
- No refund method values, refund timing, automatic refund behavior, or staff issuer capability are defined. No refund controller or application path is implemented by these migrations. The flexible method field is reserved for a later approved policy; database triggers protect caps but do not authorize a human issuer.
- The cash handler and driver identity tuples establish record integrity only. Server-side authorization, active capability/account checks, admin-only discrepancy resolution, permitted transition rules, batch creation/allocation atomicity, status updates, and audit actor validation still require application enforcement.
- Aggregate order-wide customer request allocation across multiple shipment obligations remains an application transaction invariant.
- MariaDB CHECK/FK constraints cannot prove event semantic correctness (for example, an adjustment references a declined event), or that a method/actor is policy-authorized.

### Validation performed

The full repository prerequisite schema, both Phase 2.5B migrations, all three Phase 2.5C migrations, and all four Phase 2.5D migrations were applied in order to a disposable MariaDB 10.4.32 server on port 33319 with `@@datadir` under `C:\xampp\tmp\bookify-phase25b-review\data`. The live XAMPP database on port 3306 was not used. A legacy order and approved refund request were inserted before DDL; after the migration, their request amount and currency remained NULL and no COD account was synthesized.

Disposable fixture checks accepted shipment COD account, assignment/capability tuples, a full collection with separate item/fee paid allocations, split remittance rows, an open discrepancy, an approved due reduction, and two partial refund issue events. Rejections observed:

- Over-collection: trigger SQLSTATE `45000`, “Collection exceeds outstanding shipment COD due”.
- Over-remittance allocation: trigger SQLSTATE `45000`, “Remittance exceeds unallocated collected cash”.
- Refund above approved component amount: trigger SQLSTATE `45000`.
- Refund aggregate above actual paid basis: trigger SQLSTATE `45000`.
- Attempt to mark an unsettled shipment-v1 order paid: trigger SQLSTATE `45000`.
- Duplicate collection idempotency key: `ERROR 1062`.
- Cross-driver batch/collection link and cross-shipment collection link: `ERROR 1452` foreign-key rejection.
- Update/delete of immutable collection, reconciliation, refund, and allocation evidence: `ERROR 1644` trigger rejection.
- Delete of COD account with collection history: `ERROR 1451` foreign-key rejection.
- A second open discrepancy for the same source is blocked by the unique active-slot key; partial collection is rejected by its CHECK.

Partial remittance was represented by allocations of 80 and 70 against a 150 collection, leaving 70 outstanding after the first allocation and zero after the second. An unresolved discrepancy remained open and the order payment status remained pending. The fixture and its records existed only in the disposable database.

### Verification queries

```sql
SELECT TABLE_NAME, ENGINE
FROM information_schema.TABLES
WHERE TABLE_SCHEMA = DATABASE()
  AND TABLE_NAME IN (
    'order_item_fulfillment_events','shipment_cod_accounts','shipment_cod_adjustments',
    'shipment_cod_adjustment_events','shipment_cod_cash_handler_assignments',
    'shipment_cod_cash_handler_assignment_events','shipment_cod_collection_events',
    'shipment_cod_collection_allocations','cod_remittance_batches','cod_remittance_allocations',
    'shipment_cod_discrepancy_cases','shipment_cod_discrepancy_events','cod_reconciliation_events',
    'shipment_cod_refund_requests','shipment_cod_refund_components',
    'shipment_cod_refund_request_events','shipment_cod_refund_events'
  )
ORDER BY TABLE_NAME;

SELECT TABLE_NAME, CONSTRAINT_NAME, COLUMN_NAME, REFERENCED_TABLE_NAME,
       REFERENCED_COLUMN_NAME, ORDINAL_POSITION
FROM information_schema.KEY_COLUMN_USAGE
WHERE CONSTRAINT_SCHEMA = DATABASE()
  AND REFERENCED_TABLE_NAME IS NOT NULL
  AND TABLE_NAME LIKE '%cod%'
ORDER BY TABLE_NAME, CONSTRAINT_NAME, ORDINAL_POSITION;

SELECT EVENT_OBJECT_TABLE, TRIGGER_NAME, ACTION_TIMING, EVENT_MANIPULATION
FROM information_schema.TRIGGERS
WHERE TRIGGER_SCHEMA = DATABASE() AND TRIGGER_NAME LIKE 'trg_%'
ORDER BY EVENT_OBJECT_TABLE, TRIGGER_NAME;
```

### Deployment and rollback

Do not apply these drafts until a backup is verified and the application implementation is ready. The migrations are one-time ordered DDL, not safely repeatable: in particular, the `ALTER TABLE refund_requests` and trigger creation must not be rerun after success. Check for all four migration filenames' resulting tables, indexes, foreign keys, checks, and 29 triggers before proceeding. Do not rollback by dropping financial history after operational use; recovery should be a backup restore or reviewed forward migration. No application source or live database was changed for Phase 2.5D.

## Phase 2.5D Remediation — Batch 1: collection allocation integrity

Apply the additive migration below after the four Phase 2.5D migrations. It does not rewrite D.1–D.4 and does not backfill historical allocation metadata:

1. `2026_12_01_phase2_5d_remediation_1_collection_allocation_integrity.sql`

The migration adds exact parent indexes for `(order_items.id, shipment_id, format_snapshot)` and `(shipment_destination_revision_fees.id, shipment_id, delivery_fee)`. It adds nullable `order_id` and allocation metadata for item format and delivery-fee source/amount, with composite FKs for shipment/order, the physical item tuple, and revised delivery-fee tuple. These fields remain nullable for existing allocation rows; new rows must provide them. It also adds `shipment_cod_collection_allocation_totals` and `shipment_cod_component_allocation_totals` as mutable locking summaries. A one-time `INSERT ... SELECT` initializes those summaries from existing immutable allocations only; it does not add collection or allocation ledger rows. This preserves old records without guessing their provenance.

The allocation insert trigger locks the order, shipment, collection event, and their aggregate summary rows before checking limits. It increments the summaries in the same InnoDB statement after a valid allocation is inserted. These current-read lock rows avoid stale REPEATABLE READ snapshots and make event-total and component-total checks safe under concurrent transactions. Book-price rows must identify the exact `item:<id>` physical order item in that shipment and stay within its captured line amount. Fee rows must use `shipment_delivery_fee`, identify either the checkout fee or the active approved destination-revision fee, match shipment currency, and stay within that fee. Existing D.4 UPDATE/DELETE guards on collection allocations remain in place; the migration does not replace them. The original positive-amount CHECK remains, and the insert trigger also rejects nonpositive values.

For a checkout fee, the trigger compares the stored fee amount to `order_shipments.delivery_fee` and rejects it if an approved active destination revision exists. For a revised fee, the composite FK binds the exact revision-fee row to the shipment and amount; the trigger additionally requires that revision to be active and approved. Application code must supply the metadata when it creates new allocation rows. No application source is changed here.

### Batch 1 verification

Run against a disposable MariaDB 10.4.32 database containing prerequisites and D.1–D.4, never the live database. Seed only temporary fixture rows. The expected probes are:

- One physical-item allocation plus one fee allocation totaling the collection event amount: accepted.
- Two or more allocations below the event amount: accepted.
- Any next allocation taking the event sum over `amount_collected`: rejected by `trg_scca_integrity_before_insert` with SQLSTATE `45000`.
- Competing allocations that individually fit but together exceed the event total: one waits on the parent locks and then is rejected with SQLSTATE `45000`.
- Wrong collection shipment: rejected by the composite collection FK or trigger.
- E-book/wrong-shipment item, missing physical item snapshot, or noncanonical item key: rejected by the trigger or composite item FK.
- Checkout or destination-revision fee that does not match the applicable shipment fee: rejected by the trigger or composite revision-fee FK.
- Currency mismatch: rejected by the existing shipment/currency FK.
- Zero or negative amount: rejected by the existing positive amount CHECK or trigger.
- UPDATE/DELETE against an allocation: rejected by the existing D.4 append-only triggers with SQLSTATE `45000`.

This additive migration is also one-time and not safely repeatable. Existing allocation rows retain NULL metadata, and the insert trigger applies only to new rows. Do not invent or backfill old allocation basis. The concurrent-safety guarantee assumes InnoDB transactions and that application operations commit the allocation transaction atomically.

### Batch 1 disposable MariaDB results

The prerequisite schema, B/C/D migrations, and this remediation migration were applied in order on disposable MariaDB `10.4.32-MariaDB`, port `33319`, under `C:\xampp\tmp\bookify-phase25b-review\data`. The live database was not connected to. Valid checkout-fee and physical-item allocations totaling exactly `100.00` against a `100.00` collection were accepted; two allocations totaling `50.00` against an `80.00` collection were also accepted.

For the concurrency probe, one transaction inserted a `60.00` book allocation and held its transaction open. A second session began a REPEATABLE READ transaction, performed a read first (establishing an older consistent-read snapshot), then attempted a `50.00` checkout-fee allocation against the same `100.00` collection event. The second insert waited, then failed with `ERROR 1644 (45000): Collection allocations exceed the collected event amount`; the committed sum remained `60.00` of `100.00`. This validates that the summary-row locking does not depend on a fresh transaction snapshot.

Other rejected probes and exact database evidence:

- Additional allocation exceeding the event total: `ERROR 1644 (45000): Collection allocations exceed the collected event amount`.
- Event linked to a different valid shipment/order: `ERROR 1644 (45000): Collection event does not belong to this shipment`.
- Missing/nonphysical item tuple: `ERROR 1644 (45000): Book-price allocation item is not a physical item in this shipment`.
- E-book presented as a book-price component: `ERROR 1644 (45000): Book-price allocation must identify a physical item in this shipment`.
- Component basis caps: attempts to allocate `801.00` beyond the physical item's remaining `800.00`, and `931.00` beyond the delivery fee's remaining `930.00`, were rejected with `ERROR 1644 (45000): Book-price allocations exceed the captured physical item amount` and `ERROR 1644 (45000): Delivery-fee allocations exceed the effective shipment fee`, respectively.
- Checkout fee amount different from the shipment fee: `ERROR 1644 (45000): Checkout delivery-fee allocation does not match the effective shipment fee`.
- Currency different from the shipment: `ERROR 1644 (45000): Allocation currency does not match shipment currency`.
- Zero or negative allocation: `ERROR 1644 (45000): Collection allocations must be greater than zero`.
- UPDATE and DELETE of existing allocations: `ERROR 1644 (45000): Collection allocations are append-only`.

The full Phase 2.5D and remediation migration sequence completed without DDL errors. Two pre-remediation fixture allocations remained present with their new provenance/order fields NULL; the derived event summary was `100.00`, and derived item/fee summaries were `60.00` and `40.00`. The migration does not backfill allocation provenance or create financial ledger events. No live database or application source change was made.

## Phase 2.5D Remediation — Batch 2: driver remittance integrity

Apply after D.1–D.4 and Batch 1:

1. `2026_12_01_phase2_5d_remediation_2_driver_remittance_integrity.sql`

This additive migration adds nullable `currency` metadata to remittance allocations, with composite foreign keys tying new allocation currency to both the target batch and the shipment. Historical allocation currency remains NULL rather than being inferred. Existing composite keys already bind each allocation to its batch driver and to the collection event's shipment and collecting driver; those foreign keys remain in place.

Two derived lock-summary tables serialize allocation totals: `cod_remittance_batch_allocation_totals` limits the sum assigned to a batch to its immutable declaration, and `cod_remittance_collection_allocation_totals` limits active remittances against each collection's unremitted cash. Both are initialized from existing non-void allocation rows only. Batch and collection rows are locked before current reads of these totals; updates happen in the same InnoDB transaction as the immutable allocation insert. Voiding an eligible, unreceived batch releases its derived totals while retaining the allocation evidence.

The migration adds `cod_remittance_batch_event_state`, a derived pointer table populated from existing submission and cash-receipt events. The reconciliation-event insert trigger reads/writes this helper instead of querying `cod_reconciliation_events` from a trigger on that same table, which caused MariaDB error 1442 in the prior draft. An AFTER INSERT trigger updates the pointers for new events. Event IDs intentionally have no foreign keys back to the triggering table; the append-only D.4 protections preserve the source events. Application database credentials should not write directly to this derived helper.

New batches must start as `submitted`, without receipt or review fields. A `batch_submitted` event is accepted only when the allocation total equals the declared amount; that event freezes further allocation inserts. A cash receipt is a separate immutable `cash_received` event whose actor must hold the `cash_handler` capability and whose actor, amount, and timestamp must match the batch receipt fields. Matching receipts can enter `reconciliation_pending`; differing receipts require a matching open remittance discrepancy and enter `discrepancy`. A batch can reconcile only with complete allocations, a receipt equal to the declaration, no open discrepancy on the batch or its source collections, and an administrator reconciliation event. Discrepancy resolution requires an administrator event matching the immutable original expected/actual amounts, followed by a case update with the same actor, time, and reason.

Partial remittance remains supported: a batch may declare and remit less than the driver's total unremitted collection balance, but its own allocation total must equal its declaration before submission. A nonzero receipt variance remains unreconciled even after a discrepancy case is resolved; this migration does not define a financial write-off or adjustment policy.

### Batch 2 disposable MariaDB results

The full base schema, prerequisite migrations, B/C/D migrations, Batch 1, and this migration were applied in order to a clean disposable MariaDB `10.4.32-MariaDB` instance on port `33319`, with data under `C:\xampp\tmp\bookify-phase25b-review\data`. The existing historical remittance batch and allocation were inserted before Batch 2. After migration they remained unchanged; the allocation's added currency stayed NULL and the derived batch/source totals reflected the existing `50.00` allocation. No live database was used.

Accepted cases:

- A batch with two collection allocations of `100.00` and `50.00` submitted for `150.00`, received separately by a cash handler for `150.00`, then reconciled by an administrator. The final status was `reconciled` and allocation total was `150.00`.
- A `25.00` batch allocation against a `100.00` source collection, demonstrating partial remittance while the remainder stays unremitted.
- A cash-handler receipt differing from the declaration (`20.00` declared, `18.00` received) was recorded as a discrepancy with a linked open case. An administrator resolution event and case update preserved the original amounts, actor, timestamp, and reason.

Rejected cases and exact database evidence:

- Directly inserting a batch in reconciled state: `ERROR 1644 (45000): Remittance batches must begin submitted without receipt or review fields`.
- Submitting a batch with incomplete allocations: `ERROR 1644 (45000): Remittance cannot be submitted until allocations equal the declared amount`.
- Receipt from a driver rather than a cash handler: `ERROR 1644 (45000): Cash receipt must be separately confirmed by an assigned cash handler`.
- Allocation above batch declaration: `ERROR 1644 (45000): Remittance allocations exceed the batch declared amount`.
- Allocation above source collection's remaining amount: `ERROR 1644 (45000): Remittance exceeds unremitted collection amount`.
- Wrong shipment or wrong driver: `ERROR 1644 (45000): Collection, shipment, or driver does not match`.
- Currency mismatch: `ERROR 1644 (45000): Remittance allocation currency does not match batch and shipment`.
- Reconciliation with an open batch or linked collection discrepancy: `ERROR 1644 (45000): Remittance reconciliation requires exact allocations, matching receipt, and no open discrepancy`.
- Reconciliation after discrepancy resolution but with the receipt variance still nonzero: the same rejection; the variance remains outstanding.
- Concurrent transactions with stale REPEATABLE READ snapshots attempted to over-allocate (a) the same source collection and (b) the same batch. The second transaction in each pair waited and was rejected with the applicable source-balance or declared-batch error. Totals remained at the first committed allocation.
- Allocation UPDATE/DELETE: `ERROR 1644 (45000): Remittance allocations are append-only`.
- Reconciliation-event UPDATE/DELETE: `ERROR 1644 (45000): Reconciliation events are append-only`.
- Discrepancy-event UPDATE/DELETE: `ERROR 1644 (45000): Discrepancy events are append-only`.

### Database and application boundary

The database enforces amount caps, currency and shipment/driver relationships, initial batch state, event-backed receipt and reconciliation state, submission completeness, no open discrepancy at reconciliation, and append-only evidence. Applications must still check that driver, cash-handler, dispatcher, and administrator capabilities are currently active and authorized for the requested shipment/batch; foreign keys prove capability-row existence but do not prove its `status='active'`. Cash-handler assignment coverage for a multi-shipment batch and request-level authorization remain server-side checks.

Create the batch and allocations, append the submission event, record the cash-receipt event and update the batch receipt fields, and append reconciliation/discrepancy events with their corresponding state updates in transactions. Roll back the transaction if any statement fails. The application must not write directly to the derived total or event-state tables. The exact cause of MariaDB error 1442 was the old BEFORE INSERT trigger selecting from `cod_reconciliation_events` while that same table was the triggering INSERT target; the new trigger reads the derived event-state table instead.

This migration is one-time and not safely repeatable. Preserve the batch, allocation, and event ledgers; do not drop derived history tables after use. No application source or live database was modified during Batch 2.

## Phase 2.5D Remediation — Batch 3: refund integrity

Apply after D.1–D.4, Batch 1, and Batch 2:

1. `2026_12_01_phase2_5d_remediation_3_refund_integrity.sql`

This additive migration adds nullable `item_format_snapshot` to `shipment_cod_refund_components` with `chk_scrc_format_snapshot` and composite FK `fk_scrc_physical_item` to `order_items(id, shipment_id, format_snapshot)`, binding new `book_price` refund components to `Physical` items without fabricating metadata on any historical rows. It creates four derived lock-summary and event-state tables: `shipment_cod_refund_customer_request_totals`, `shipment_cod_refund_component_totals`, `shipment_cod_refund_request_totals`, and `shipment_cod_refund_component_issue_totals`, initialized once from existing records. Triggers read and lock these derived tables (plus Batch 1's `shipment_cod_component_allocation_totals`) instead of querying their own triggering tables, avoiding MariaDB error 1442 and stale `REPEATABLE READ` snapshots.

The triggers enforce:

- **Customer refund request limits:** `shipment_cod_refund_requests` obligations must match `refund_requests.currency`, reference a non-rejected `reduce_due` adjustment, and stay within `refund_requests.requested_amount` both individually and across multiple shipments (`shipment_cod_refund_customer_request_totals`).
- **Refund component integrity:** New components are only allowed while the parent obligation is `pending_approval`, must use canonical keys (`item:<order_item_id>` for `Physical` `book_price` or `shipment_delivery_fee` for `delivery_fee`), freeze identity/requested fields, forbid modification or deletion after leaving `pending_approval`, and forbid clearing `amount_approved`.
- **Refund request state machine & event backing:** `shipment_cod_refund_request_events` is validated before insert; obligation status transitions require matching immutable event evidence, administrator authorization on approvals/rejections/issuance, and exact component/issued totals (blocking premature `issued` status and reopening of terminal `issued`/`rejected`/`cancelled` obligations).
- **Refund issuance & source record protection:** `shipment_cod_refund_events` issuance requires administrator authorization (`users.role = 'admin'`) and locks derived approved, issued, and Batch 1 paid component totals. Linked `refund_requests` and `shipment_cod_adjustments` rows are protected against status reversion, identity/currency mutation, deletion, or amount reduction below linked obligations.

### Batch 3 disposable MariaDB results

The complete prerequisite schema, Phase 2.5B–D migrations, Batch 1, Batch 2, and Batch 3 were applied in order to a clean disposable MariaDB `10.4.32-MariaDB` instance on port `33320` under `C:\xampp\tmp\bookify-batch3-test\data` (the live port `3306` database was not used, and the temporary instance/datadir was shut down and removed afterward). All 26 verification probes passed:

- Valid administrator approval (`150.00` PHP across `item:1` and `shipment_delivery_fee`), partial issuance (`60.00`), and full issuance (`40.00` + `50.00`) transitioning `approved_pending_issue` -> `partially_issued` -> `issued`.
- Single-shipment and combined cross-shipment obligations exceeding `refund_requests.requested_amount`: `ERROR 1644 (45000): Refund obligations exceed customer refund request amount`.
- Concurrent `REPEATABLE READ` stale-snapshot probe exceeding `refund_requests.requested_amount`: waited on lock and rejected with `ERROR 1644 (45000): Refund obligations exceed customer refund request amount`.
- Invalid component key and `E-book` refund component: `ERROR 1644 (45000): Book-price refund component must use canonical key item:<id> and Physical format`.
- Post-approval component modification, deletion, and approval clearing: `ERROR 1644 (45000)` rejections (`Refund component identity and requested amount are immutable`, `Approved or post-pending refund components cannot be deleted`, `Refund components cannot be modified after the obligation leaves pending approval`, `Approved refund obligation amount and approver are immutable`).
- Issuance exceeding approved amount and approval/issuance exceeding Batch 1 paid component allocations: `ERROR 1644 (45000): Refund exceeds approved component amount` and `ERROR 1644 (45000): Approved refunds exceed actual paid component allocations`.
- Concurrent `REPEATABLE READ` stale-snapshot issuance exceeding approved amount: waited and rejected with `ERROR 1644 (45000): Refund exceeds approved component amount`.
- Premature `issued` status (`60.00` of `150.00` issued) and terminal state reopening: `ERROR 1644 (45000): Full issue status requires actual issued events equal to approved amount` and `ERROR 1644 (45000): Terminal refund obligation cannot be modified`.
- Missing approval event evidence and non-admin approval event: `ERROR 1644 (45000): Refund approval requires matching immutable approval event evidence` and `ERROR 1644 (45000): Refund approval event requires an administrator and valid pending transition`.
- Mutating linked `refund_requests` or `shipment_cod_adjustments`: `ERROR 1644 (45000)` rejections (`Approved customer refund request linked to obligations cannot change status`, `Customer refund request amount cannot be reduced below linked obligations`, `COD adjustment amount cannot be reduced below linked refund obligation`, `Approved COD adjustment linked to refund obligations cannot be reverted`).
- Append-only `UPDATE`/`DELETE` on `shipment_cod_refund_request_events` and `shipment_cod_refund_events`: `ERROR 1644 (45000)` rejections.
- Historical record preservation on a second disposable schema (`bookify_hist`) loaded through Batch 2 with a legacy `NULL`-amount `refund_requests` row: Batch 3 applied cleanly and preserved `requested_amount=NULL`, `currency=NULL`, `status='approved'`.
- Zero MariaDB Error 1442 occurrences across all triggers.

### Batch 3 boundaries and application requirements

Allowed `refund_method` values, refund timing, and any non-admin refund issuer permissions remain unapproved policy decisions; keep operational refund issuance disabled in application code until approved, and do not enable partial doorstep COD collection. Application transactions must still verify active user/account status, enforce lock order (`refund_requests` -> `shipment_cod_accounts` -> `shipment_cod_adjustments` -> `shipment_cod_refund_requests` -> `shipment_cod_refund_components` -> events), write matching `shipment_cod_refund_request_events` before advancing `shipment_cod_refund_requests.status`, and never write directly to the derived total/state tables. No application source or live database was modified during Batch 3.

## Phase 2.5D Remediation — Batch 4: COD account and adjustment integrity

Apply after D.1–D.4 and Batches 1–3:

1. `2026_12_01_phase2_5d_remediation_4_cod_account_adjustment_integrity.sql`

This additive migration creates two derived helper tables initialized once from existing committed records: `shipment_cod_account_ledger_totals` (tracking per-shipment approved `additional_due`, `reduce_due`, `write_off`, `collected_total`, and `refunded_total`) and `shipment_cod_adjustment_event_state` (tracking `requested`, `approved`, and `rejected` event IDs). Using derived tables and `AFTER INSERT`/`AFTER UPDATE` triggers (including `FOLLOWS` triggers on `shipment_cod_refund_events` and `shipment_cod_adjustments`) avoids MariaDB error 1442 and stale `REPEATABLE READ` snapshots without duplicating Batch 1–3 protections.

The triggers enforce:

- **COD account integrity (`shipment_cod_accounts`):** New accounts require a non-cancelled/non-returned `shipment_v1` `cash_on_delivery` shipment, `current_expected_amount = initial_expected_amount`, and valid initial status (`awaiting_collection` or `not_due`). Updates freeze `shipment_id` and `initial_expected_amount`, enforce `current_expected_amount = initial_expected_amount + approved_additional_due_total - approved_reduce_due_total - approved_write_off_total`, block reopening terminal `cancelled`/`not_due` accounts, and verify supporting collection/remittance/discrepancy/refund/shipment evidence for `partially_collected`, `collected_pending_remittance`, `remitted_pending_reconciliation`, `refund_pending`, `discrepancy`, `reconciled`, `cancelled`, and `not_due` transitions. Deletion is blocked.
- **Adjustment integrity (`shipment_cod_adjustments`, `shipment_cod_adjustment_events`):** New `authorized_user` adjustments must start `pending_approval` with an active creator; `automatic_order_rule` adjustments are blocked once any collection exists and must reference a seller `declined` event by the same actor. `reduce_due` and `write_off` adjustments cannot reduce due below zero, and `write_off` cannot reduce due below retained unrefunded cash. Events are validated before insert, `authorized_user` approval/rejection requires an administrator and matching immutable event evidence, approved/rejected adjustments are terminal and immutable, and deletion is blocked.

### Batch 4 disposable MariaDB results

The complete prerequisite schema, Phase 2.5B–D migrations, and Batches 1–4 were applied in order to a clean disposable MariaDB `10.4.32-MariaDB` instance on port `33321` under `C:\xampp\tmp\bookify-batch4-test\data` (the live port `3306` database was not used, and the temporary instance/datadir was shut down and removed afterward). All 28 verification probes passed:

- Valid COD account creation (`250.00` PHP `awaiting_collection`), Batch 1 collection allocation, valid `reduce_due` adjustment (`100.00`) with event evidence, Batch 3 refund approval/issuance (`100.00`), Batch 2 remittance/reconciliation (`250.00`), and `not_due` closure after remaining due reduction (`100.00`).
- Invalid COD account linkage (missing or cancelled shipment), immutable `initial_expected_amount`, tampered `current_expected_amount`, premature `reconciled`, premature `cancelled` closure with outstanding balance, and reopening terminal `not_due`: `ERROR 1644 (45000)` rejections.
- Invalid adjustment amount (`ERROR 4025`), `reduce_due` exceeding due (`ERROR 1644`), `write_off` below retained unrefunded cash (`ERROR 1644`), cross-shipment item FK (`ERROR 1452`), post-collection automatic seller-decline (`ERROR 1644`), duplicate `request_key` (`ERROR 1062`), non-admin approval (`ERROR 1644`), approval without event evidence (`ERROR 1644`), and modification/deletion/reversion of approved adjustments (`ERROR 1644`).
- Concurrent `REPEATABLE READ` stale-snapshot probes for adjustment approval exceeding due and account state regression after reconciliation: waited on lock and rejected with `ERROR 1644 (45000)`.
- Historical preservation on a second disposable schema (`bookify_hist4`) loaded through Batch 3 with a pre-Batch 4 COD account (`100.00` due) and approved `reduce_due` adjustment (`50.00`): Batch 4 applied cleanly and initialized `shipment_cod_account_ledger_totals` accurately.
- Zero MariaDB Error 1442 occurrences across all triggers.

### Batch 4 boundaries and application requirements

Application code must still verify active session/user/capability status, wrap COD account updates alongside their triggering adjustment/collection/remittance/refund events in single InnoDB transactions, follow the documented lock order (`orders` -> `order_shipments` -> `shipment_cod_accounts` -> `shipment_cod_adjustments` -> ledger/derived tables), and never write directly to `shipment_cod_account_ledger_totals` or `shipment_cod_adjustment_event_state`. Unresolved policy decisions (allowed `refund_method` values, refund timing, non-admin refund issuer permissions, and partial doorstep COD collection) remain unchanged and disabled. No application source or live database was modified during Batch 4.

## Phase 2.5D Remediation — Batch 5: collection snapshot and account sync fixes

Apply after D.1–D.4 and Batches 1–4:

1. `2026_12_01_phase2_5d_remediation_5_concurrency_and_sync_fixes.sql`

This additive migration replaces D.4's `trg_scce_limit_before_insert` so COD collection limit checks lock `shipment_cod_accounts` and `shipment_cod_account_ledger_totals` (`FOR UPDATE`) instead of running an unprotected `SUM(amount_collected)` consistent read on `shipment_cod_collection_events` under `REPEATABLE READ`. It also rejects collections against closed (`cancelled`/`not_due`) accounts or when `shipment_cod_accounts.current_expected_amount` is out of sync with `initial_expected_amount` plus approved adjustments in `shipment_cod_account_ledger_totals`.

### Batch 5 disposable MariaDB results

The complete prerequisite schema, Phase 2.5B–D migrations, and Batches 1–5 were applied in order to a clean disposable MariaDB `10.4.32-MariaDB` instance on port `33322` under `C:\xampp\tmp\bookify-batch5-test\data` (the live port `3306` database was not used, and the temporary instance/datadir was shut down and removed afterward). All 11 multi-step concurrency and end-to-end probes passed:

- **Stale `REPEATABLE READ` collection snapshot:** Connection B established a snapshot before Connection A committed a full `350.00` collection; Connection B's subsequent `100.00` collection was rejected with `ERROR 1644 (45000): Collection exceeds outstanding shipment COD due`.
- **Concurrent collection & remittance allocations:** Separate connections concurrently allocated Shipment 2's collection and Shipment 1's remittance/reconciliation without deadlock or error.
- **Concurrent refund approval & adjustment approval:** Separate connections following the documented lock order (`shipment_cod_accounts FOR UPDATE` first) serialized cleanly without deadlock and synced `current_expected_amount` to `200.00`.
- **Out-of-sync account due rejection:** Approving an adjustment without updating `shipment_cod_accounts.current_expected_amount` blocked collection with `ERROR 1644 (45000): COD account expected amount is out of sync with approved adjustments`.
- **Full adjustment & multi-shipment settlement lifecycle:** Passed `automatic_order_rule` seller-decline (`-50.00`), destination-revision repricing (`additional_due +20.00`), `write_off` (`-20.00`), collection after multiple adjustments (`200.00`), post-remittance refund issuance (`100.00`), multi-shipment reconciliation, `orders.payment_status = 'paid'`, and zero MariaDB Error 1442 occurrences.

### Remaining application lock-order requirement

Because `trg_scrr_approval_guard_before_update` (Batch 3) locks `shipment_cod_accounts` -> `shipment_cod_adjustments` while `trg_scodadj_integrity_before_update` (Batch 4) locks `shipment_cod_adjustments` -> `shipment_cod_accounts`, application transactions updating `shipment_cod_adjustments` or `shipment_cod_refund_requests` must acquire `orders` -> `order_shipments` -> `shipment_cod_accounts` `FOR UPDATE` at the start of the transaction. Likewise, collection + allocations must commit atomically before remittance. No application source or live database was modified during Batch 5.





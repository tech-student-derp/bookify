# Bookify Delivery System Phase 2.5A — DDL Dependency Map

**Prepared:** 2026-11-30

**Scope:** Repository SQL inspection and migration dependency planning only. No SQL was executed and no live database was accessed.

## 1. Repository schema findings

The authoritative definitions available in this repository are `database/bookify.sql` plus the ordered migrations under `database/migrations/`. `database/bookify.sql` creates the database and initial `users`/`seller_applications` tables; later tables and columns come from migration files. These files establish repository definitions, but do not prove the exact live installation state. No live schema was queried for this task.

| Table | Verified repository definition and relationships | Existing indexes / engine / relevant enums |
| --- | --- | --- |
| `users` | `id INT UNSIGNED NOT NULL AUTO_INCREMENT` PK; `first_name VARCHAR(100)`, `last_name VARCHAR(100)`, `email VARCHAR(254) UNIQUE`, `password_hash VARCHAR(255)`, nullable `contact_number VARCHAR(20)`, `role ENUM('customer','seller','staff','admin')`, `is_verified TINYINT(1)`, verification fields, created/updated timestamps. Phase 2 adds `account_status ENUM('active','suspended') NOT NULL DEFAULT 'active'`; avatar migration later adds `avatar_key VARCHAR(53) NULL`. | `uq_users_email`, `idx_users_role`, `idx_users_verification_token`; InnoDB, `utf8mb4_unicode_ci`. No delivery-specific capability columns exist. |
| `book_listings` | `id INT UNSIGNED` PK; `seller_id INT UNSIGNED NULL`; `created_by INT UNSIGNED NOT NULL`; `reviewed_by INT UNSIGNED NULL`; price `DECIMAL(10,2)`; `condition` and `format` enums; `source ENUM('seller','bookify')`; listing/publication/availability enums. Later migrations add inventory, format/fulfillment/commission snapshots, listing moderation fields, and `fulfillment_location_id BIGINT UNSIGNED NULL`. | Visibility/source/seller/created/category indexes, later seller-fulfillment and location indexes. InnoDB, utf8mb4. Seller/creator/reviewer FKs target `users`; fulfillment location FK targets `fulfillment_locations(id)` with `RESTRICT`. |
| `orders` | `id BIGINT UNSIGNED` PK; `customer_id INT UNSIGNED`; status enum `pending, awaiting_seller_confirmation, confirmed, processing, ready_for_dispatch, out_for_delivery, delivered, cancelled`; `subtotal`, `delivery_fee`, `total DECIMAL(10,2)`; recipient/address text snapshots; cancellation state/reason/reviewer fields; timestamps. Phase 9 adds nullable `payment_method ENUM('cash_on_delivery')` and nullable `payment_status ENUM('pending','paid')`. | Customer/status/cancellation indexes. InnoDB, utf8mb4. Customer FK to `users`; cancellation reviewer FK to `users`. No fulfillment discriminator, checkout idempotency columns, or shipment totals yet. |
| `order_items` | `id, order_id BIGINT UNSIGNED`; `book_listing_id INT UNSIGNED NULL`; `seller_id INT UNSIGNED NULL`; listing source enum; title/author snapshots; quantity `INT UNSIGNED`; unit price `DECIMAL(10,2)`; timestamps. Phase 5 adds `format_snapshot ENUM('Physical','E-book')`, fulfillment status enum (`pending`,`confirmed`,`declined`,`dispatched`,`access_granted`), fulfillment note/time, inventory flag, and commission snapshots. Phase 9 adds condition snapshot. | `order_id`, listing, seller, seller/fulfillment indexes. InnoDB, utf8mb4. FKs to orders (`CASCADE`), listing (`SET NULL`), seller user (`SET NULL`). No shipment link. |
| `deliveries` | `id, order_id BIGINT UNSIGNED`; nullable `assigned_staff_id INT UNSIGNED`; status enum `pending, assigned, picked_up, out_for_delivery, delivered, failed, cancelled`; notes/timestamps. Phase 4 adds nullable `delivered_at`. | Unique `uq_deliveries_order`; staff/status and status indexes. InnoDB, utf8mb4. Order FK currently `ON DELETE CASCADE`; staff FK `SET NULL`. Preserve this legacy single-delivery path and its uniqueness unchanged. |
| `fulfillment_locations` | `id BIGINT UNSIGNED`; `owner_type ENUM('seller','bookify')`; nullable `seller_id INT UNSIGNED`; label/address/contact fields; `locality_entity_id BIGINT UNSIGNED NOT NULL`; nullable barangay ID; status `active/inactive`; timestamps. | Owner/status, locality, barangay indexes. InnoDB, utf8mb4. FKs to users and locality entities; owner-pair CHECK. Seller primary-location migration adds a nullable `seller_profiles.primary_fulfillment_location_id BIGINT UNSIGNED` FK. |
| PSGC tables | `psgc_dataset_versions.id BIGINT UNSIGNED`; edition/source/checksum/status/audit fields and generated nullable `active_slot`; `locality_entities.id BIGINT UNSIGNED` with geographic-level/status enums; `locality_versions.id BIGINT UNSIGNED`, dataset/entity IDs, `psgc_code VARCHAR(20)`, name, level, nullable parent-version ID and mapping status; `locality_continuity_reviews` with dataset/entity IDs, relationship/review enums and actor. | Version/code/entity/parent/continuity indexes and unique keys; all InnoDB, utf8mb4. Parent hierarchy uses `(dataset_version_id,parent_version_id) -> locality_versions(dataset_version_id,id)`. Active edition is represented by a nullable generated unique slot. |
| `refund_requests` | `id, order_id BIGINT UNSIGNED`; `customer_id INT UNSIGNED`; reason/decision text; status enum `pending/approved/rejected`; nullable reviewer ID/time; request/update timestamps. | Status/date, order, customer indexes. InnoDB, utf8mb4. FKs order/customer `RESTRICT`, reviewer `SET NULL`. No amount, currency, shipment, component, or refund-issue data. |
| Existing COD/payment | No separate COD ledger/account/remittance tables exist in the repository migrations. COD is represented by Phase 9 order-level nullable payment method/status; checkout sets COD and `pending`. Current single-order collection is application behavior audited through `admin_audit_logs`, not a shipment cash ledger. | `admin_audit_logs` has actor/target/time indexes and nullable `users` actor FK. No shipment collection, driver liability, remittance, or reconciliation tables. |

All the above declarations use InnoDB and `utf8mb4_unicode_ci`, except where a column itself specifies another character set. Relevant unsigned widths are `users.id INT UNSIGNED`, `book_listings.id/seller_id INT UNSIGNED`, order/item/delivery IDs `BIGINT UNSIGNED`, and fulfillment/location/locality IDs `BIGINT UNSIGNED`.

Primary source files inspected: [`database/bookify.sql`](../database/bookify.sql), [`2026_11_22_phase2_backoffice.sql`](../database/migrations/2026_11_22_phase2_backoffice.sql), [`2026_11_22_phase3_operations.sql`](../database/migrations/2026_11_22_phase3_operations.sql), [`2026_11_23_phase5_seller_ecosystem.sql`](../database/migrations/2026_11_23_phase5_seller_ecosystem.sql), [`2026_11_29_phase1_psgc_locality_foundation.sql`](../database/migrations/2026_11_29_phase1_psgc_locality_foundation.sql), [`2026_11_29_phase2_fulfillment_locations.sql`](../database/migrations/2026_11_29_phase2_fulfillment_locations.sql), [`2026_11_29_phase9_checkout.sql`](../database/migrations/2026_11_29_phase9_checkout.sql), [Phase 2.1 schema proposal](DELIVERY_SYSTEM_PHASE_2_1_DATABASE_SCHEMA.md), and [Phase 1 lifecycle document](DELIVERY_SYSTEM_PHASE_1_SHIPMENT_LIFECYCLE.md). Other migration files were inspected for ordering, idempotency, and transaction/rollback conventions.

### Repository conflicts and limits

- `database/bookify.sql` is a baseline, not a complete current schema. It does not define the order, listing, delivery, Phase 1 locality, Phase 2 location, or Phase 9 payment schema. Those are defined in separate migrations.
- `seller_profiles` is declared in both `2026_11_24_phase3_store_profiles.sql` and Phase 5. They are materially compatible for core columns but duplicate creation logic; the later seller-avatar migration alters it. Phase 2.5 must alter the existing profile table and must not create a competing profile definition.
- `deliveries.order_id` uses `ON DELETE CASCADE`, while the approved proposal requires preserving historical shipment/financial records and keeping `deliveries` untouched. The new shipment FK must use `RESTRICT`; do not “fix” the legacy FK in this phase.
- `order_items.order_id` also cascades to item deletion. New history relationships must use `RESTRICT` and preserve order items; the existing FK is not changed by this dependency map.
- Some proposal parent keys are not present yet, e.g. `(orders.id, fulfillment_model)`, `(orders.id, customer_id)`, `(order_items.id, shipment_id)`, `(order_items.id, order_id, shipment_id)`, `(book_listings.id, seller_id)`, `(fulfillment_locations.id, owner_type/seller_id)`, and rate/ruleset composite keys. They must be created before their child FKs.
- The Phase 2.1 proposal has been revised through Phase 2.4.3 and introduces `shipment_cod_collection_allocations`, `shipment_cod_refund_components`, currency snapshots, and corresponding exact component FKs. These are proposal-only objects; no migration currently defines them.

## 2. Existing migration conventions

| Convention | Finding |
| --- | --- |
| Naming/order | `YYYY_MM_DD_<phase-or-feature>_<description>.sql`; order is conveyed by date and filename, but same-day files are not guaranteed unique ordering unless the suffix/dependencies are followed. |
| Idempotency | Common patterns are `CREATE TABLE IF NOT EXISTS`, MariaDB `ADD COLUMN IF NOT EXISTS`, `CREATE INDEX IF NOT EXISTS`, or information-schema/`PREPARE` checks for FK creation. `IF NOT EXISTS` does not validate an existing object's definition. A rerun can therefore leave an incorrect partial schema undetected. |
| Transactions | Existing files do not wrap DDL in explicit transactions. MariaDB DDL implicitly commits; a multi-file migration is not atomic. |
| Rollback | No down-migration convention or paired rollback files were found. Existing comments call out additive/re-runnable behavior; recovery is by backup/forward repair, not automated reversal. |
| Tracking | No migration registry/table or application runner was found in repository SQL. Files are applied manually (phpMyAdmin/CLI) with their comments documenting prerequisites. The actual live migration history is not available from repository files and was not queried. |
| Documentation | SQL headers state phase, prerequisite order, and additive/safety notes. Project docs are Markdown with source references, matrices, compatibility and rollout sections. |

## 3. New-table dependency matrix

Every table below is proposed in the Phase 2.1 document, not currently present in repository migrations. “Parent index” means the cited parent tuple must be a PK or UNIQUE key before the child FK is added. IDs follow the proposal's widths: order/item/shipment/location/PSGC/rule-set IDs `BIGINT UNSIGNED`; user/listing/seller IDs `INT UNSIGNED`.

### Batch A — Shipment, fulfillment, and locality foundations

| New table | Parent tables / FK tuples | Required parent unique keys and child indexes | Existing-table changes / cross-batch dependency |
| --- | --- | --- | --- |
| `seller_profile_status_events` | `seller_profiles(user_id)`, `users(id)` | parent profile PK; index actor and seller IDs; unique `(id,seller_user_id)` | Adds seller deactivation state to `seller_profiles`; prerequisite for Batch A listing-availability events and Batch B shipment exceptions. |
| `seller_listing_availability_events` | `book_listings(id,seller_id)`, seller status event `(id,seller_user_id)` | add listing unique `(id,seller_id)` and event unique `(id,seller_user_id)`; child composite indexes | Depends on seller status events; preserves listing history. |
| `delivery_zone_rule_sets` | `psgc_dataset_versions(id)`, `users(id)` admin actors | unique `(id,psgc_dataset_version_id)` and active slot; actor indexes | Requires Phase 1 active/reviewed PSGC foundation. |
| `delivery_zone_rule_set_events` | rule-set `(id,psgc_dataset_version_id)`, admin `users(id)` | parent composite unique; matching child indexes | Append-only administrator audit. |
| `delivery_zone_rates` | rule set `(id)` | unique `(rule_set_id,zone_code,fee)` for shipment/revision fee references | Requires agreed zone enum and admin-approved rates; fees must snapshot exact matching rate. |
| `delivery_zone_pair_overrides` | rule set and locality-version records | parent unique route/rule tuple; source/destination/edition indexes | Directional, reviewed, edition-scoped routes; unmapped routes block checkout. |
| `order_shipments` | `orders(id,fulfillment_model)`, `fulfillment_locations(id,owner_type/seller_id)`, `locality_versions(dataset_version_id,entity_id)`, rule sets/rates | add the proposal's composite UNIQUE keys to orders, locations, rule set; locality version already has `(dataset_version_id,entity_id)`; matching child indexes | Alters `orders` with fulfillment discriminator/idempotency and snapshots currency. Depends on all Phase 1/2 foundations and zone tables. |
| `order_item_fulfillment_events` | `order_items(id,order_id,shipment_id)`, `order_shipments(id,order_id)`, users | add order-item composite unique keys and shipment `(id,order_id)`; matching child indexes | Depends on `order_items.shipment_id` and Batches B/C for downstream event references. |
| `order_destination_revisions` | `orders(id,customer_id)`, users | add `orders(id,customer_id)` unique; actor tuple indexes | Append-preserving destination snapshots; pre-pickup policy. |
| `order_destination_revision_events` | revision `(id,order_id)`, users, ruleset/PSGC version | revision composite unique; child indexes | Depends on revision table and approved ruleset tables. |
| `shipment_destination_revision_fees` | revision/order/locality, shipment/order, ruleset/rate, locality version | exact parent unique keys for revision, shipment, ruleset, rate; child indexes | Depends on shipment table, destination revision, and rates. Binds revised fees to each shipment. |

### Batch B — Driver capability, assignment, lifecycle and exceptions

| New table | Parent tables / FK tuples | Required parent unique keys and child indexes | Existing-table changes / cross-batch dependency |
| --- | --- | --- | --- |
| `delivery_staff_capabilities` | `users(id)` | PK `(user_id,capability)`; lookup indexes | Three independent capabilities only; generic staff role grants none. |
| `delivery_staff_capability_events` | capability `(user_id,capability)`, admin/staff users | child `(user_id,capability)` and actor indexes | Append-only grant/revoke history. |
| `shipment_assignments` | `order_shipments(id,order_id)`, capability `(user_id,capability)`, users/admin | shipment unique tuple; grant composite key; child indexes | Requires shipment and explicit driver capability. |
| `shipment_assignment_events` | assignment `(id,shipment_id)`, optional prior assignment tuple, users | assignment unique; child indexes | Assignment history and custody handoff. |
| `shipment_status_history` | shipment/order `(id,order_id)`, actor user | shipment parent unique; child timeline/actor indexes | Current status stays on shipment; history is append-only. |
| `shipment_delivery_attempts` | shipment/order, assignment/shipment, actor user | shipment and assignment composite unique keys; child indexes | Each attempt references an assignment for that same shipment. |
| `shipment_exceptions` | shipment/order, attempt/shipment, seller profile event/owner where applicable, users | exact composite parents and child indexes | Requires seller lifecycle event table in Batch A. |
| `shipment_exception_history` | exception, actor users | exception PK; event timeline/actor indexes | Append-only state changes. |
| `shipment_return_item_inspections` | shipment/order, order item/order/shipment, users | shipment and item unique tuples; child indexes | Depends on `order_items.shipment_id`; return/restock decisions are audited separately. |
| `shipment_return_inspection_events` | inspection, actor user | parent PK; inspection timeline/actor indexes | Append-only inspection decisions. |

### Batch C — COD accounts, collections, adjustments, remittances and reconciliation

| New table | Parent tables / FK tuples | Required parent unique keys and child indexes | Existing-table changes / cross-batch dependency |
| --- | --- | --- | --- |
| `shipment_cod_accounts` | `order_shipments(id)` | shipment PK/FK | One COD account per shipment; does not rewrite existing order payment fields. |
| `shipment_cod_adjustments` | COD account/shipment; optional item/shipment; fulfillment event/item/shipment; destination fee/shipment; users | add parent composite uniques; child indexes; nullable item tuple needs explicit CHECK and still-non-null account FK | Depends on Batch A destination fee and item events. |
| `shipment_cod_adjustment_events` | adjustment/shipment, actor users | adjustment composite unique; event/actor indexes | Immutable request/approval trail. |
| `shipment_cod_cash_handler_assignments` | COD account, cash-handler capability, admin/users | capability composite PK; assignment unique tuple; active-slot unique | Capability-dependent account scope. |
| `shipment_cod_cash_handler_assignment_events` | assignment/shipment/handler, admin user | exact assignment unique key; event/actor indexes | Preserves administrative assignment history. |
| `shipment_cod_collection_events` | COD account/shipment; assignment/shipment/driver; capability and cash-handler assignment; users | assignment and capability parent unique keys; collection `(id,shipment_id)` and `(id,shipment_id,collector_driver_user_id)` uniques; child indexes | Driver collection record. `partial` outcome remains disabled pending policy. |
| `shipment_cod_collection_allocations` | collection event/shipment; optional order item/shipment | add collection `(id,shipment_id)`; order-item `(id,shipment_id)` unique; matching child indexes | Required by Phase 2.4.3 to establish actual paid item-price vs delivery-fee basis. |
| `cod_remittance_batches` | liable driver capability, submitting user/capability, admin/user | capability key and batch composite unique keys; child indexes | Batch of driver cash custody transfer. |
| `cod_remittance_allocations` | batch/driver, collection/shipment/liable-driver, submitter/handler assignment | exact batch, collection, assignment composite keys; child indexes | Enforces no cross-driver or cross-shipment allocation. |
| `shipment_cod_discrepancy_cases` | optional collection/shipment or remittance batch; users | collection `(id,shipment_id)`, unique active slots; child indexes | One case scope per source; reconciliation cannot bypass unresolved cases. |
| `shipment_cod_discrepancy_events` | discrepancy case, administrator user | case key; event/actor indexes | Resolution history; administrator-only. |
| `cod_reconciliation_events` | batch and administrator/user actor | batch PK/unique; child indexes | Reconciliation evidence; no mutable collection rewrite. |

### Batch D — Refund component allocations, obligations, approvals and immutable issue events

| New table | Parent tables / FK tuples | Required parent unique keys and child indexes | Existing-table changes / cross-batch dependency |
| --- | --- | --- | --- |
| `shipment_cod_refund_requests` | COD adjustment/shipment; shipment/order; existing `refund_requests(id,order_id,customer_id)`; users | add existing refund request unique `(id,order_id,customer_id)`; exact shipment/adjustment keys; child request/status/actor indexes | Alters existing `refund_requests` with nullable legacy-compatible requested amount/currency; new shipment requests require values. Depends on Batch C. |
| `shipment_cod_refund_components` | refund obligation/shipment/order; optional item/shipment | obligation composite unique; order item composite unique; component unique keys and nullable fee-slot unique; child indexes | Exact `book_price` item or `delivery_fee` shipment component; ties to Batch C paid allocations transactionally. |
| `shipment_cod_refund_request_events` | obligation/order/shipment; optional all-non-null exact component tuple; actor users | exact component unique and obligation unique; actor/timeline indexes | Append-only created/approved/rejected/issued state audit. Approval server-authorized to administrator. |
| `shipment_cod_refund_events` | obligation/order/shipment; exact refund component/currency; issuer user | component parent unique tuple; matching child indexes; unique idempotency key | Immutable actual issue events; cumulative caps require serialized transactions, not CHECK alone. |

## 4. Foreign-key dependency map

```mermaid
flowchart TD
  U[users] --> R[orders / existing refund_requests]
  PSGC[Phase 1 PSGC tables] --> FL[fulfillment_locations / zone rules]
  FL --> OS[order_shipments]
  R --> OS
  OS --> OI[order_items.shipment_id]
  OI --> IFE[order_item_fulfillment_events]
  OS --> B[assignments, statuses, attempts, exceptions]
  U --> CAP[delivery_staff_capabilities]
  CAP --> B
  OS --> COD[shipment_cod_accounts]
  COD --> C[collection events / adjustments]
  OI --> C
  B --> C
  C --> REM[remittance / discrepancy / reconciliation]
  C --> PAID[collection component allocations]
  COD --> REF[refund obligations]
  R --> REF
  OI --> COMP[refund components]
  PAID --> COMP
  REF --> COMP
  COMP --> ISSUE[refund events]
  OS --> DEST[destination revisions and revision fees]
  DEST --> C
```

Create each parent key before its first child FK. Build `orders`/`order_items` alterations and their new composite unique keys before `order_shipments`/event FKs; create shipments and destinations before COD; create collection events before collection paid-basis allocations and remittance/discrepancy references; create refund obligations before components, then component events/issues. For the COD adjustment's destination-fee FK, create the fee table first and add that FK afterward to avoid a cycle.

The proposal intentionally uses optional nullable composite tuples for e-book/legacy shipment links, optional barangay/item references, and active-slot indexes. MariaDB skips the composite parent check if any child component is NULL. Pair each with the proposal's explicit CHECK and separate mandatory owner/account FK; never assume a nullable tuple proves ownership.

## 5. Proposed migration file order

The exact filenames are recommendations, following current `YYYY_MM_DD_phaseX_description.sql` naming. Apply only after the preflight confirms all prerequisite migrations are present and structurally correct.

| Order | Proposed file | Contents / dependency reason |
| --- | --- | --- |
| 1 | `2026_11_30_phase2_5b_shipment_foundation.sql` | Add seller lifecycle columns/events; order fulfillment marker/idempotency and currency-compatible snapshot fields; order-item nullable shipment/model fields and parent unique keys; refund request amount/currency and required parent unique; other parent unique keys. Create seller lifecycle and zone rule-set/rate tables. No historical backfill. |
| 2 | `2026_11_30_phase2_5c_shipment_fulfillment.sql` | Create `order_shipments`, then item shipment FK/event; assignments/capabilities, shipment status, attempts/exceptions/return records; destination revisions/fees. Rates/localities already exist. |
| 3 | `2026_11_30_phase2_5d_shipment_cod_reconciliation.sql` | Create COD accounts/adjustments/events, cash-handler assignments, collection events and paid-component allocation, remittance batches/allocations, discrepancy and reconciliation records. |
| 4 | `2026_11_30_phase2_5e_shipment_refunds.sql` | Create shipment refund obligations, component rows, request events and immutable issue events; depends on prior COD collection allocations and the legacy refund request extension. |

These are dependency batches, not files created by this task. Phase 2.5B–2.5E should generate and statically inspect each file separately. Existing migration files must remain untouched. Avoid adding a migration registry in this phase unless the project separately approves a runner/tracking convention.

## 6. MariaDB 10.4.32 compatibility concerns

- Use InnoDB on every new table. Match FK integer width and signedness exactly; user/listing IDs are `INT UNSIGNED`, order/item/shipment/location/locality IDs are `BIGINT UNSIGNED`.
- Every referenced composite tuple must have a parent PK/UNIQUE key. Explicitly create a child BTREE index with the FK columns in the same leading order; do not rely on InnoDB's implicit index creation.
- Use database-unique FK names (MariaDB versions before 12.1 require FK constraint names to be schema-wide unique). Prefix names by migration/table and keep under MariaDB's identifier limit.
- FK-participating ENUM definitions, ordering, character set, and collation must match exactly. Existing enum definitions are recorded in Section 1; proposal-defined enums must be byte-for-byte consistent across their FK columns.
- CHECK constraints are supported in MariaDB 10.4, but only enforce row-local predicates. Aggregate fee equality, payment/refund totals, current capability authorization, and cross-row statuses require locked transactions.
- Unique indexes allow multiple NULL values. The proposal's nullable `active_slot` pattern is valid only if a CHECK synchronizes status and slot. Do not use partial-index syntax.
- Generated `active_slot` exists in the Phase 1 PSGC migration as a PERSISTENT generated column. If copying that approach for other active slots, verify the expression and indexed generated-column behavior on MariaDB 10.4.32 in a disposable environment before final DDL.
- `ADD COLUMN IF NOT EXISTS` and `CREATE INDEX IF NOT EXISTS` are used by existing migrations, but do not validate wrong pre-existing definitions. New migration reruns must use structural guards or explicitly require a preflight; “idempotent” must not mask a partial/wrong object.
- DDL implicitly commits; no multi-file transaction/automatic rollback is available. Use backups and forward-repair planning. Keep `foreign_key_checks` and `check_constraint_checks` enabled.
- No runtime MariaDB test was performed here. Syntax and engine behavior remain unverified until isolated MariaDB 10.4.32 execution.

## 7. Unresolved implementation blockers

| Blocker / conflict | Evidence and impact | Smallest safe correction / gate |
| --- | --- | --- |
| Live schema state cannot be established from repository files | Repository SQL documents intended definitions and migrations but not which files are applied to the current database. | Before deployment, read-only live preflight of tables, columns, indexes, FKs, and migration history. Do not apply Phase 2.5 based on filename presence. |
| Destination revision model includes optional `customer_accepted_by_user_id` despite the same proposal requiring explicit customer acceptance for fee increases | The matrix permits nullable consent actor, but policy text may allow activation only after acceptance. | Preserve proposed column nullability if a revision can have no fee increase; enforce acceptance conditionally in the same transaction for any increase. Confirm the exact column/conditional constraint when drafting. |
| `order_items` legacy `ON DELETE CASCADE` conflicts with proposal's historical preservation intent | Existing order deletion can cascade to item rows; new shipment/financial history must not cascade. | New tables use `RESTRICT`; do not alter the legacy FK in this phase. Operationally prohibit deletion of orders with shipment/financial history. Consider an independent order-retention change only after approval. |
| `deliveries` and order-item legacy FKs cascade | Existing single-delivery and order item constraints are destructive on parent deletion, but proposal prohibits migration of old rows and wants their history preserved. | Leave them intact for compatibility; use no new cascade paths and do not delete legacy parent rows. A future separately approved retention migration may revise these. |
| Order/status and payment enum expansion compatibility | Current order and payment enums do not include shipment aggregate statuses. Existing consumers may reject new values. | Add enum values only in the additive alteration; do not emit them until APIs/UI/reporting are updated. This is a later application rollout blocker, not a parent-FK blocker. |
| Exact `orders` and `order_items` deployment definitions may differ from the migration snapshot | Idempotent `ADD COLUMN IF NOT EXISTS` can conceal a partially applied or drifted schema. | Live `SHOW CREATE TABLE`/information-schema preflight and guarded alters; report any drift before application. |
| `shipment_cod_collection_allocations` is newly required for paid-component refund caps | It is not in existing SQL; its parent `(collection_event_id,shipment_id)` key must be added to collection events and its item FK must reference the new `(order_items.id,shipment_id)` key. | Create it only after those parent keys and collection events, and enforce allocation sums/caps in locked transactions. |
| Refund component FKs contain nullable item identity for delivery-fee rows | MariaDB skips any composite FK containing NULL. | Reference the all-NOT-NULL `component_key` tuple for issue/event integrity; retain a separate optional item/shipment FK and type/NULL CHECK as specified. |
| No central migration tracker or rollback convention | Existing history is manually applied; `IF NOT EXISTS` alone cannot prove correctness or completion. | Guide must require recording each applied file externally and run postcondition verification; use forward repair, not destructive down scripts. |

No verified parent table or repository column is wholly absent for the proposal's immediate dependencies: orders, order items, deliveries, users, listings, fulfillment locations, locality versions/datasets, refund requests, and COD/payment fields all have repository definitions. The missing objects are the new shipment architecture itself and the explicit composite parent keys that the first migration batch must add.

## 8. Recommended Phase 2.5B–2.5E sequence

1. **2.5B — Existing-table and shipment foundations:** Freeze a live schema preflight checklist; add only nullable/default-compatible columns and exact parent unique keys; create seller lifecycle and reviewed zone-rule structures. Verify existing rows remain unchanged and no historical locality/address is mapped.
2. **2.5C — Fulfillment and lifecycle:** Create shipment snapshots, item links, destination revision history/fees, driver capability and assignment history, lifecycle/attempt/exception/return tables. Keep legacy `deliveries` untouched. Check every FK tuple against the parent keys before proceeding.
3. **2.5D — COD custody and reconciliation:** Create shipment COD accounts, adjustments, collection/paid-basis allocations, remittance, discrepancy, and reconciliation tables. Document that totals, driver matching, and no-overallocation rely on transaction locks and unique idempotency keys.
4. **2.5E — Refunds:** Extend legacy refund requests compatibly, create shipment obligations and exact item/fee components, then append-only approval and issue events. Ensure approved plus issued amounts cannot race past the actual collected component allocation. Do not enable issue methods or staff issuance until operational authorization is approved.

For each batch: perform a repository diff review, MariaDB 10.4.32 syntax review, disposable-database apply/postcondition test, and independent read-only live preflight before any live deployment. Never combine DDL execution with this dependency-planning phase.

## 9. Scope confirmation

Only this dependency map is created. Existing migrations and source files are not modified. No SQL, DDL, or DML was executed; no live database connection or test records were used.

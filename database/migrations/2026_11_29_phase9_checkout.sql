-- Bookify Phase 9: checkout, payment state, and immutable order condition snapshots.
-- Apply after Phase 3 operations and Phase 5 seller ecosystem migrations.
-- This migration is additive and is not applied automatically to the live database.

ALTER TABLE orders
  ADD COLUMN IF NOT EXISTS payment_method ENUM('cash_on_delivery') NULL DEFAULT NULL AFTER total,
  ADD COLUMN IF NOT EXISTS payment_status ENUM('pending', 'paid') NULL DEFAULT NULL AFTER payment_method;

ALTER TABLE order_items
  ADD COLUMN IF NOT EXISTS condition_snapshot VARCHAR(30) NULL DEFAULT NULL AFTER author_snapshot,
  ADD COLUMN IF NOT EXISTS fulfillment_note TEXT NULL AFTER fulfillment_status,
  ADD COLUMN IF NOT EXISTS fulfillment_updated_at DATETIME NULL DEFAULT NULL AFTER fulfillment_note,
  ADD COLUMN IF NOT EXISTS inventory_committed TINYINT(1) NOT NULL DEFAULT 0 AFTER fulfillment_updated_at;

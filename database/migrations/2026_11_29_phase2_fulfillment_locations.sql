-- Phase 2: seller and Bookify-owned fulfillment locations.
-- Apply the Phase 1 PSGC locality migration first, then activate a reviewed
-- locality edition before creating fulfillment locations through the UI.
-- Additive only: existing profiles, listings, orders, and inventory are retained.

CREATE TABLE IF NOT EXISTS fulfillment_locations (
  id BIGINT UNSIGNED NOT NULL AUTO_INCREMENT,
  owner_type ENUM('seller','bookify') NOT NULL,
  seller_id INT UNSIGNED NULL,
  label VARCHAR(120) NOT NULL,
  street_address VARCHAR(255) NOT NULL,
  locality_entity_id BIGINT UNSIGNED NOT NULL,
  barangay_entity_id BIGINT UNSIGNED NULL,
  postal_code VARCHAR(12) NULL,
  pickup_contact_name VARCHAR(160) NOT NULL,
  pickup_contact_number VARCHAR(20) NOT NULL,
  status ENUM('active','inactive') NOT NULL DEFAULT 'active',
  created_at DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP,
  updated_at DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP ON UPDATE CURRENT_TIMESTAMP,
  PRIMARY KEY (id),
  KEY idx_fulfillment_owner_status (owner_type, seller_id, status),
  KEY idx_fulfillment_locality (locality_entity_id),
  KEY idx_fulfillment_barangay (barangay_entity_id),
  CONSTRAINT chk_fulfillment_owner_pair CHECK (
    (owner_type = 'seller' AND seller_id IS NOT NULL)
    OR (owner_type = 'bookify' AND seller_id IS NULL)
  ),
  CONSTRAINT fk_fulfillment_seller
    FOREIGN KEY (seller_id) REFERENCES users (id) ON DELETE RESTRICT,
  CONSTRAINT fk_fulfillment_locality
    FOREIGN KEY (locality_entity_id) REFERENCES locality_entities (id) ON DELETE RESTRICT,
  CONSTRAINT fk_fulfillment_barangay
    FOREIGN KEY (barangay_entity_id) REFERENCES locality_entities (id) ON DELETE RESTRICT
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

ALTER TABLE book_listings
  ADD COLUMN IF NOT EXISTS fulfillment_location_id BIGINT UNSIGNED NULL AFTER seller_id;

CREATE INDEX IF NOT EXISTS idx_book_listings_fulfillment_location
  ON book_listings (fulfillment_location_id);

SET @fulfillment_location_fk_exists = (
  SELECT COUNT(*) FROM information_schema.KEY_COLUMN_USAGE
  WHERE CONSTRAINT_SCHEMA = DATABASE()
    AND TABLE_NAME = 'book_listings'
    AND CONSTRAINT_NAME = 'fk_book_listings_fulfillment_location'
    AND COLUMN_NAME = 'fulfillment_location_id'
);
SET @fulfillment_location_fk_sql = IF(
  @fulfillment_location_fk_exists = 0,
  'ALTER TABLE book_listings ADD CONSTRAINT fk_book_listings_fulfillment_location FOREIGN KEY (fulfillment_location_id) REFERENCES fulfillment_locations (id) ON DELETE RESTRICT',
  'SELECT 1'
);
PREPARE fulfillment_location_fk_stmt FROM @fulfillment_location_fk_sql;
EXECUTE fulfillment_location_fk_stmt;
DEALLOCATE PREPARE fulfillment_location_fk_stmt;

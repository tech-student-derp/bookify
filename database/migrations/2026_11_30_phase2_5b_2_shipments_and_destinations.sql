-- Bookify Phase 2.5B.2: shipment snapshots and destination revision history.
-- Requires the 2.5B.1 zone rules migration and Phase 1/2/3/5 prerequisites.
-- Additive only: legacy rows retain the default legacy model and NULL shipment.
-- Draft only; validate on disposable MariaDB 10.4.32 before any deployment.

ALTER TABLE orders
  ADD COLUMN IF NOT EXISTS fulfillment_model
    ENUM('legacy_single_delivery','shipment_v1') NOT NULL DEFAULT 'legacy_single_delivery',
  ADD COLUMN IF NOT EXISTS checkout_request_key VARCHAR(80) NULL,
  ADD COLUMN IF NOT EXISTS checkout_request_hash BINARY(32) NULL,
  ADD UNIQUE KEY uq_orders_id_fulfillment_model (id, fulfillment_model),
  ADD UNIQUE KEY uq_orders_id_customer (id, customer_id),
  ADD UNIQUE KEY uq_orders_customer_checkout_key (customer_id, checkout_request_key),
  ADD CONSTRAINT chk_orders_checkout_key_pair CHECK (
    (checkout_request_key IS NULL AND checkout_request_hash IS NULL)
    OR (checkout_request_key IS NOT NULL AND checkout_request_hash IS NOT NULL)
  );

ALTER TABLE fulfillment_locations
  ADD UNIQUE KEY uq_fulfillment_id_owner_type (id, owner_type),
  ADD UNIQUE KEY uq_fulfillment_id_seller (id, seller_id),
  ADD UNIQUE KEY uq_fulfillment_id_locality (id, locality_entity_id),
  ADD UNIQUE KEY uq_fulfillment_id_barangay (id, barangay_entity_id);

ALTER TABLE order_items
  ADD COLUMN IF NOT EXISTS shipment_id BIGINT UNSIGNED NULL,
  ADD COLUMN IF NOT EXISTS fulfillment_model_snapshot
    ENUM('legacy_single_delivery','shipment_v1') NOT NULL DEFAULT 'legacy_single_delivery',
  ADD UNIQUE KEY uq_order_items_id_order (id, order_id),
  ADD UNIQUE KEY uq_order_items_id_order_shipment (id, order_id, shipment_id),
  ADD UNIQUE KEY uq_order_items_id_shipment (id, shipment_id),
  ADD KEY idx_order_items_shipment_order (shipment_id, order_id),
  ADD KEY idx_order_items_shipment_source (shipment_id, listing_source),
  ADD KEY idx_order_items_shipment_seller (shipment_id, seller_id),
  ADD KEY idx_order_items_model (order_id, fulfillment_model_snapshot),
  ADD CONSTRAINT fk_order_items_order_model
    FOREIGN KEY (order_id, fulfillment_model_snapshot)
    REFERENCES orders (id, fulfillment_model) ON DELETE RESTRICT ON UPDATE RESTRICT;

CREATE TABLE IF NOT EXISTS order_shipments (
  id BIGINT UNSIGNED NOT NULL AUTO_INCREMENT,
  order_id BIGINT UNSIGNED NOT NULL,
  fulfillment_model_snapshot ENUM('legacy_single_delivery','shipment_v1') NOT NULL DEFAULT 'shipment_v1',
  fulfillment_location_id BIGINT UNSIGNED NOT NULL,
  owner_type ENUM('seller','bookify') NOT NULL,
  owner_user_id INT UNSIGNED NULL,
  owner_display_name_snapshot VARCHAR(150) NULL,
  pickup_location_label VARCHAR(120) NOT NULL,
  pickup_address_line VARCHAR(255) NOT NULL,
  pickup_postal_code VARCHAR(12) NULL,
  pickup_contact_name VARCHAR(160) NOT NULL,
  pickup_contact_number VARCHAR(20) NOT NULL,
  psgc_dataset_version_id BIGINT UNSIGNED NOT NULL,
  pickup_locality_entity_id BIGINT UNSIGNED NOT NULL,
  pickup_barangay_entity_id BIGINT UNSIGNED NULL,
  pickup_locality_code VARCHAR(20) NOT NULL,
  pickup_locality_name VARCHAR(200) NOT NULL,
  pickup_region_code VARCHAR(20) NOT NULL,
  pickup_region_name VARCHAR(200) NOT NULL,
  pickup_province_code VARCHAR(20) NULL,
  pickup_province_name VARCHAR(200) NULL,
  destination_recipient_name VARCHAR(200) NOT NULL,
  destination_phone VARCHAR(20) NOT NULL,
  destination_address_line VARCHAR(255) NOT NULL,
  destination_barangay VARCHAR(120) NOT NULL,
  destination_city VARCHAR(120) NOT NULL,
  destination_province VARCHAR(120) NOT NULL,
  destination_region VARCHAR(120) NOT NULL,
  destination_postal_code VARCHAR(12) NULL,
  destination_locality_entity_id BIGINT UNSIGNED NOT NULL,
  destination_barangay_entity_id BIGINT UNSIGNED NULL,
  destination_locality_code VARCHAR(20) NOT NULL,
  destination_locality_name VARCHAR(200) NOT NULL,
  destination_region_code VARCHAR(20) NOT NULL,
  destination_region_name VARCHAR(200) NOT NULL,
  destination_province_code VARCHAR(20) NULL,
  destination_province_name VARCHAR(200) NULL,
  zone_rule_set_id BIGINT UNSIGNED NOT NULL,
  delivery_zone ENUM('nearby','same_region','other_regions','inter_island_distant') NOT NULL,
  delivery_fee DECIMAL(10,2) NOT NULL,
  currency CHAR(3) CHARACTER SET ascii NOT NULL DEFAULT 'PHP',
  fee_calculated_at DATETIME NOT NULL,
  status ENUM('pending_seller_confirmation','seller_confirmed','preparing_package','ready_for_pickup','driver_assigned','picked_up','in_transit','out_for_delivery','delivery_exception','return_to_sender','delivered','cancelled','returned_to_origin') NOT NULL,
  status_updated_at DATETIME NOT NULL,
  created_at DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP,
  updated_at DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP ON UPDATE CURRENT_TIMESTAMP,
  PRIMARY KEY (id),
  UNIQUE KEY uq_shipments_order_location (order_id, fulfillment_location_id),
  UNIQUE KEY uq_shipments_id_order (id, order_id),
  UNIQUE KEY uq_shipments_id_order_psgc_pickup (id, order_id, psgc_dataset_version_id, pickup_locality_entity_id),
  UNIQUE KEY uq_shipments_id_owner_type (id, owner_type),
  UNIQUE KEY uq_shipments_id_owner (id, owner_user_id),
  KEY idx_shipments_order_model (order_id, fulfillment_model_snapshot),
  KEY idx_shipments_order_location (order_id, fulfillment_location_id),
  KEY idx_shipments_location_type (fulfillment_location_id, owner_type),
  KEY idx_shipments_location_owner (fulfillment_location_id, owner_user_id),
  KEY idx_shipments_location_locality (fulfillment_location_id, pickup_locality_entity_id),
  KEY idx_shipments_location_barangay (fulfillment_location_id, pickup_barangay_entity_id),
  KEY idx_shipments_owner (owner_user_id),
  KEY idx_shipments_pickup_locality (psgc_dataset_version_id, pickup_locality_entity_id),
  KEY idx_shipments_pickup_barangay (psgc_dataset_version_id, pickup_barangay_entity_id),
  KEY idx_shipments_destination_locality (psgc_dataset_version_id, destination_locality_entity_id),
  KEY idx_shipments_destination_barangay (psgc_dataset_version_id, destination_barangay_entity_id),
  KEY idx_shipments_rules_psgc (zone_rule_set_id, psgc_dataset_version_id),
  KEY idx_shipments_rules_zone_fee (zone_rule_set_id, delivery_zone, delivery_fee),
  KEY idx_shipments_order_status (order_id, status),
  KEY idx_shipments_owner_status (owner_type, owner_user_id, status),
  KEY idx_shipments_status_created (status, created_at),
  CONSTRAINT chk_shipments_model CHECK (fulfillment_model_snapshot = 'shipment_v1'),
  CONSTRAINT chk_shipments_owner_pair CHECK (
    (owner_type = 'seller' AND owner_user_id IS NOT NULL AND owner_display_name_snapshot IS NOT NULL)
    OR (owner_type = 'bookify' AND owner_user_id IS NULL AND owner_display_name_snapshot IS NULL)
  ),
  CONSTRAINT fk_shipments_order_model FOREIGN KEY (order_id, fulfillment_model_snapshot)
    REFERENCES orders (id, fulfillment_model) ON DELETE RESTRICT ON UPDATE RESTRICT,
  CONSTRAINT fk_shipments_location_type FOREIGN KEY (fulfillment_location_id, owner_type)
    REFERENCES fulfillment_locations (id, owner_type) ON DELETE RESTRICT ON UPDATE RESTRICT,
  CONSTRAINT fk_shipments_location_owner FOREIGN KEY (fulfillment_location_id, owner_user_id)
    REFERENCES fulfillment_locations (id, seller_id) ON DELETE RESTRICT ON UPDATE RESTRICT,
  CONSTRAINT fk_shipments_location_locality FOREIGN KEY (fulfillment_location_id, pickup_locality_entity_id)
    REFERENCES fulfillment_locations (id, locality_entity_id) ON DELETE RESTRICT ON UPDATE RESTRICT,
  CONSTRAINT fk_shipments_location_barangay FOREIGN KEY (fulfillment_location_id, pickup_barangay_entity_id)
    REFERENCES fulfillment_locations (id, barangay_entity_id) ON DELETE RESTRICT ON UPDATE RESTRICT,
  CONSTRAINT fk_shipments_owner_user FOREIGN KEY (owner_user_id)
    REFERENCES users (id) ON DELETE RESTRICT ON UPDATE RESTRICT,
  CONSTRAINT fk_shipments_psgc FOREIGN KEY (psgc_dataset_version_id)
    REFERENCES psgc_dataset_versions (id) ON DELETE RESTRICT ON UPDATE RESTRICT,
  CONSTRAINT fk_shipments_pickup_locality FOREIGN KEY (psgc_dataset_version_id, pickup_locality_entity_id)
    REFERENCES locality_versions (dataset_version_id, entity_id) ON DELETE RESTRICT ON UPDATE RESTRICT,
  CONSTRAINT fk_shipments_pickup_barangay FOREIGN KEY (psgc_dataset_version_id, pickup_barangay_entity_id)
    REFERENCES locality_versions (dataset_version_id, entity_id) ON DELETE RESTRICT ON UPDATE RESTRICT,
  CONSTRAINT fk_shipments_destination_locality FOREIGN KEY (psgc_dataset_version_id, destination_locality_entity_id)
    REFERENCES locality_versions (dataset_version_id, entity_id) ON DELETE RESTRICT ON UPDATE RESTRICT,
  CONSTRAINT fk_shipments_destination_barangay FOREIGN KEY (psgc_dataset_version_id, destination_barangay_entity_id)
    REFERENCES locality_versions (dataset_version_id, entity_id) ON DELETE RESTRICT ON UPDATE RESTRICT,
  CONSTRAINT fk_shipments_rules_psgc FOREIGN KEY (zone_rule_set_id, psgc_dataset_version_id)
    REFERENCES delivery_zone_rule_sets (id, psgc_dataset_version_id) ON DELETE RESTRICT ON UPDATE RESTRICT,
  CONSTRAINT fk_shipments_rate FOREIGN KEY (zone_rule_set_id, delivery_zone, delivery_fee)
    REFERENCES delivery_zone_rates (rule_set_id, zone_code, fee) ON DELETE RESTRICT ON UPDATE RESTRICT
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;


ALTER TABLE order_items
  ADD CONSTRAINT fk_order_items_shipment_order FOREIGN KEY (shipment_id, order_id)
    REFERENCES order_shipments (id, order_id) ON DELETE RESTRICT ON UPDATE RESTRICT,
  ADD CONSTRAINT fk_order_items_shipment_source FOREIGN KEY (shipment_id, listing_source)
    REFERENCES order_shipments (id, owner_type) ON DELETE RESTRICT ON UPDATE RESTRICT,
  ADD CONSTRAINT fk_order_items_shipment_seller FOREIGN KEY (shipment_id, seller_id)
    REFERENCES order_shipments (id, owner_user_id) ON DELETE RESTRICT ON UPDATE RESTRICT,
  ADD CONSTRAINT chk_order_items_shipment_model CHECK (
    (fulfillment_model_snapshot = 'legacy_single_delivery' AND shipment_id IS NULL)
    OR (fulfillment_model_snapshot = 'shipment_v1' AND
      ((format_snapshot = 'Physical' AND shipment_id IS NOT NULL)
       OR (format_snapshot = 'E-book' AND shipment_id IS NULL)))
  ),
  ADD CONSTRAINT chk_order_items_shipment_owner CHECK (
    shipment_id IS NULL
    OR (listing_source = 'seller' AND seller_id IS NOT NULL)
    OR (listing_source = 'bookify' AND seller_id IS NULL)
  );

CREATE TABLE IF NOT EXISTS order_destination_revisions (
  id BIGINT UNSIGNED NOT NULL AUTO_INCREMENT,
  order_id BIGINT UNSIGNED NOT NULL,
  revision_no SMALLINT UNSIGNED NOT NULL,
  recipient_name VARCHAR(200) NOT NULL,
  recipient_phone VARCHAR(20) NOT NULL,
  destination_address_line VARCHAR(255) NOT NULL,
  destination_barangay_text VARCHAR(120) NULL,
  destination_city VARCHAR(120) NOT NULL,
  destination_province VARCHAR(120) NOT NULL,
  destination_region VARCHAR(120) NOT NULL,
  destination_postal_code VARCHAR(12) NULL,
  psgc_dataset_version_id BIGINT UNSIGNED NULL,
  destination_locality_entity_id BIGINT UNSIGNED NULL,
  destination_barangay_entity_id BIGINT UNSIGNED NULL,
  destination_locality_code VARCHAR(20) NOT NULL,
  destination_locality_name VARCHAR(200) NOT NULL,
  destination_barangay_code VARCHAR(20) NULL,
  destination_barangay_name VARCHAR(200) NULL,
  destination_province_code VARCHAR(20) NULL,
  destination_province_name VARCHAR(200) NULL,
  destination_region_code VARCHAR(20) NOT NULL,
  destination_region_name VARCHAR(200) NOT NULL,
  zone_rule_set_id BIGINT UNSIGNED NULL,
  requested_by_user_id INT UNSIGNED NOT NULL,
  request_reason VARCHAR(1000) NOT NULL,
  requested_at DATETIME NOT NULL,
  status ENUM('pending','approved','rejected','superseded','withdrawn') NOT NULL DEFAULT 'pending',
  active_slot TINYINT NULL,
  customer_accepted_at DATETIME NULL,
  customer_accepted_by_user_id INT UNSIGNED NULL,
  reviewed_by_user_id INT UNSIGNED NULL,
  review_reason VARCHAR(1000) NULL,
  reviewed_at DATETIME NULL,
  created_at DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP,
  PRIMARY KEY (id),
  UNIQUE KEY uq_odr_id_order (id, order_id),
  UNIQUE KEY uq_odr_id_order_psgc_locality (id, order_id, psgc_dataset_version_id, destination_locality_entity_id),
  UNIQUE KEY uq_odr_order_revision (order_id, revision_no),
  UNIQUE KEY uq_odr_order_active_slot (order_id, active_slot),
  KEY idx_odr_requester (order_id, requested_by_user_id),
  KEY idx_odr_consent (order_id, customer_accepted_by_user_id),
  KEY idx_odr_locality (psgc_dataset_version_id, destination_locality_entity_id),
  KEY idx_odr_barangay (psgc_dataset_version_id, destination_barangay_entity_id),
  KEY idx_odr_rules_psgc (zone_rule_set_id, psgc_dataset_version_id),
  KEY idx_odr_requested (requested_by_user_id, requested_at),
  KEY idx_odr_reviewer (reviewed_by_user_id, reviewed_at),
  KEY idx_odr_consent_user (customer_accepted_by_user_id),
  CONSTRAINT chk_odr_rules_psgc_pair CHECK (
    (zone_rule_set_id IS NULL AND psgc_dataset_version_id IS NULL)
    OR (zone_rule_set_id IS NOT NULL AND psgc_dataset_version_id IS NOT NULL)
  ),
  CONSTRAINT chk_odr_consent_pair CHECK (
    (customer_accepted_at IS NULL AND customer_accepted_by_user_id IS NULL)
    OR (customer_accepted_at IS NOT NULL AND customer_accepted_by_user_id IS NOT NULL)
  ),
  CONSTRAINT chk_odr_locality_pair CHECK (
    (psgc_dataset_version_id IS NULL AND destination_locality_entity_id IS NULL)
    OR (psgc_dataset_version_id IS NOT NULL AND destination_locality_entity_id IS NOT NULL)
  ),
  CONSTRAINT chk_odr_barangay_requires_locality CHECK (
    destination_barangay_entity_id IS NULL OR
    (psgc_dataset_version_id IS NOT NULL AND destination_locality_entity_id IS NOT NULL)
  ),
  CONSTRAINT chk_odr_active_slot CHECK (
    (status = 'approved' AND active_slot IS NOT NULL AND active_slot = 1)
    OR (status <> 'approved' AND active_slot IS NULL)
  ),
  CONSTRAINT chk_odr_unapproved_unbound CHECK (
    status NOT IN ('pending','rejected','withdrawn') OR
    (psgc_dataset_version_id IS NULL AND destination_locality_entity_id IS NULL
      AND destination_barangay_entity_id IS NULL AND zone_rule_set_id IS NULL)
  ),
  CONSTRAINT chk_odr_approved_binding CHECK (
    status NOT IN ('approved','superseded') OR
    (psgc_dataset_version_id IS NOT NULL AND destination_locality_entity_id IS NOT NULL
      AND zone_rule_set_id IS NOT NULL AND destination_locality_code IS NOT NULL
      AND destination_locality_name IS NOT NULL AND destination_region_code IS NOT NULL
      AND destination_region_name IS NOT NULL)
  ),
  CONSTRAINT fk_odr_order FOREIGN KEY (order_id) REFERENCES orders (id) ON DELETE RESTRICT ON UPDATE RESTRICT,
  CONSTRAINT fk_odr_customer FOREIGN KEY (order_id, requested_by_user_id)
    REFERENCES orders (id, customer_id) ON DELETE RESTRICT ON UPDATE RESTRICT,
  CONSTRAINT fk_odr_consent_customer FOREIGN KEY (order_id, customer_accepted_by_user_id)
    REFERENCES orders (id, customer_id) ON DELETE RESTRICT ON UPDATE RESTRICT,
  CONSTRAINT fk_odr_psgc FOREIGN KEY (psgc_dataset_version_id)
    REFERENCES psgc_dataset_versions (id) ON DELETE RESTRICT ON UPDATE RESTRICT,
  CONSTRAINT fk_odr_locality FOREIGN KEY (psgc_dataset_version_id, destination_locality_entity_id)
    REFERENCES locality_versions (dataset_version_id, entity_id) ON DELETE RESTRICT ON UPDATE RESTRICT,
  CONSTRAINT fk_odr_barangay FOREIGN KEY (psgc_dataset_version_id, destination_barangay_entity_id)
    REFERENCES locality_versions (dataset_version_id, entity_id) ON DELETE RESTRICT ON UPDATE RESTRICT,
  CONSTRAINT fk_odr_rules_psgc FOREIGN KEY (zone_rule_set_id, psgc_dataset_version_id)
    REFERENCES delivery_zone_rule_sets (id, psgc_dataset_version_id) ON DELETE RESTRICT ON UPDATE RESTRICT,
  CONSTRAINT fk_odr_requester FOREIGN KEY (requested_by_user_id)
    REFERENCES users (id) ON DELETE RESTRICT ON UPDATE RESTRICT,
  CONSTRAINT fk_odr_consent_user FOREIGN KEY (customer_accepted_by_user_id)
    REFERENCES users (id) ON DELETE RESTRICT ON UPDATE RESTRICT,
  CONSTRAINT fk_odr_reviewer FOREIGN KEY (reviewed_by_user_id)
    REFERENCES users (id) ON DELETE RESTRICT ON UPDATE RESTRICT
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

CREATE TABLE IF NOT EXISTS order_destination_revision_events (
  id BIGINT UNSIGNED NOT NULL AUTO_INCREMENT,
  revision_id BIGINT UNSIGNED NOT NULL,
  order_id BIGINT UNSIGNED NOT NULL,
  event_type ENUM('requested','customer_accepted','approved','rejected','activated','superseded','withdrawn') NOT NULL,
  from_status ENUM('pending','approved','rejected','superseded','withdrawn') NULL,
  to_status ENUM('pending','approved','rejected','superseded','withdrawn') NOT NULL,
  actor_user_id INT UNSIGNED NULL,
  actor_role_snapshot VARCHAR(32) NOT NULL,
  actor_name_snapshot VARCHAR(201) NULL,
  reason VARCHAR(1000) NULL,
  zone_rule_set_id BIGINT UNSIGNED NULL,
  psgc_dataset_version_id BIGINT UNSIGNED NULL,
  request_key VARCHAR(80) NOT NULL,
  occurred_at DATETIME NOT NULL,
  PRIMARY KEY (id),
  UNIQUE KEY uq_odre_request (request_key),
  KEY idx_odre_revision (revision_id, order_id),
  KEY idx_odre_order_time (order_id, occurred_at, id),
  KEY idx_odre_actor_time (actor_user_id, occurred_at),
  KEY idx_odre_rules_psgc (zone_rule_set_id, psgc_dataset_version_id),
  CONSTRAINT chk_odre_rules_psgc_pair CHECK (
    (zone_rule_set_id IS NULL AND psgc_dataset_version_id IS NULL)
    OR (zone_rule_set_id IS NOT NULL AND psgc_dataset_version_id IS NOT NULL)
  ),
  CONSTRAINT fk_odre_revision FOREIGN KEY (revision_id, order_id)
    REFERENCES order_destination_revisions (id, order_id) ON DELETE RESTRICT ON UPDATE RESTRICT,
  CONSTRAINT fk_odre_actor FOREIGN KEY (actor_user_id)
    REFERENCES users (id) ON DELETE SET NULL ON UPDATE RESTRICT,
  CONSTRAINT fk_odre_rules_psgc FOREIGN KEY (zone_rule_set_id, psgc_dataset_version_id)
    REFERENCES delivery_zone_rule_sets (id, psgc_dataset_version_id) ON DELETE RESTRICT ON UPDATE RESTRICT
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

CREATE TABLE IF NOT EXISTS shipment_destination_revision_fees (
  id BIGINT UNSIGNED NOT NULL AUTO_INCREMENT,
  destination_revision_id BIGINT UNSIGNED NOT NULL,
  order_id BIGINT UNSIGNED NOT NULL,
  shipment_id BIGINT UNSIGNED NOT NULL,
  zone_rule_set_id BIGINT UNSIGNED NOT NULL,
  psgc_dataset_version_id BIGINT UNSIGNED NOT NULL,
  pickup_locality_entity_id BIGINT UNSIGNED NOT NULL,
  destination_locality_entity_id BIGINT UNSIGNED NOT NULL,
  delivery_zone ENUM('nearby','same_region','other_regions','inter_island_distant') NOT NULL,
  delivery_fee DECIMAL(10,2) NOT NULL,
  calculated_at DATETIME NOT NULL,
  PRIMARY KEY (id),
  UNIQUE KEY uq_sdrf_revision_shipment (destination_revision_id, shipment_id),
  UNIQUE KEY uq_sdrf_id_shipment (id, shipment_id),
  KEY idx_sdrf_revision_order (destination_revision_id, order_id),
  KEY idx_sdrf_revision_destination (destination_revision_id, order_id, psgc_dataset_version_id, destination_locality_entity_id),
  KEY idx_sdrf_shipment_order (shipment_id, order_id),
  KEY idx_sdrf_shipment_pickup (shipment_id, order_id, psgc_dataset_version_id, pickup_locality_entity_id),
  KEY idx_sdrf_rules_psgc (zone_rule_set_id, psgc_dataset_version_id),
  KEY idx_sdrf_rules_zone_fee (zone_rule_set_id, delivery_zone, delivery_fee),
  KEY idx_sdrf_pickup_locality (psgc_dataset_version_id, pickup_locality_entity_id),
  KEY idx_sdrf_destination_locality (psgc_dataset_version_id, destination_locality_entity_id),
  CONSTRAINT chk_sdrf_fee CHECK (delivery_fee > 0),
  CONSTRAINT fk_sdrf_revision_order FOREIGN KEY (destination_revision_id, order_id)
    REFERENCES order_destination_revisions (id, order_id) ON DELETE RESTRICT ON UPDATE RESTRICT,
  CONSTRAINT fk_sdrf_shipment_order FOREIGN KEY (shipment_id, order_id)
    REFERENCES order_shipments (id, order_id) ON DELETE RESTRICT ON UPDATE RESTRICT,
  CONSTRAINT fk_sdrf_shipment_pickup_locality FOREIGN KEY
    (shipment_id, order_id, psgc_dataset_version_id, pickup_locality_entity_id)
    REFERENCES order_shipments (id, order_id, psgc_dataset_version_id, pickup_locality_entity_id)
    ON DELETE RESTRICT ON UPDATE RESTRICT,
  CONSTRAINT fk_sdrf_revision_destination FOREIGN KEY
    (destination_revision_id, order_id, psgc_dataset_version_id, destination_locality_entity_id)
    REFERENCES order_destination_revisions (id, order_id, psgc_dataset_version_id, destination_locality_entity_id)
    ON DELETE RESTRICT ON UPDATE RESTRICT,
  CONSTRAINT fk_sdrf_rules_psgc FOREIGN KEY (zone_rule_set_id, psgc_dataset_version_id)
    REFERENCES delivery_zone_rule_sets (id, psgc_dataset_version_id) ON DELETE RESTRICT ON UPDATE RESTRICT,
  CONSTRAINT fk_sdrf_rate FOREIGN KEY (zone_rule_set_id, delivery_zone, delivery_fee)
    REFERENCES delivery_zone_rates (rule_set_id, zone_code, fee) ON DELETE RESTRICT ON UPDATE RESTRICT,
  CONSTRAINT fk_sdrf_pickup_locality FOREIGN KEY (psgc_dataset_version_id, pickup_locality_entity_id)
    REFERENCES locality_versions (dataset_version_id, entity_id) ON DELETE RESTRICT ON UPDATE RESTRICT,
  CONSTRAINT fk_sdrf_destination_locality FOREIGN KEY (psgc_dataset_version_id, destination_locality_entity_id)
    REFERENCES locality_versions (dataset_version_id, entity_id) ON DELETE RESTRICT ON UPDATE RESTRICT
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

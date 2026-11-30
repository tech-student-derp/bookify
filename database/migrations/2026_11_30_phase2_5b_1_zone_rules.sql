-- Bookify Phase 2.5B.1: versioned locality delivery-zone rules.
-- Requires Phase 1 PSGC locality tables and Phase 2 fulfillment_locations.
-- Additive draft for MariaDB 10.4.32. Do not run against production without
-- backup, preflight, and disposable-database DDL validation.

CREATE TABLE IF NOT EXISTS delivery_zone_rule_sets (
  id BIGINT UNSIGNED NOT NULL AUTO_INCREMENT,
  version_code VARCHAR(40) NOT NULL,
  psgc_dataset_version_id BIGINT UNSIGNED NOT NULL,
  status ENUM('draft','approved','active','retired') NOT NULL DEFAULT 'draft',
  active_slot TINYINT NULL,
  created_by INT UNSIGNED NOT NULL,
  reviewed_by INT UNSIGNED NULL,
  approved_by INT UNSIGNED NULL,
  activated_by INT UNSIGNED NULL,
  retired_by INT UNSIGNED NULL,
  created_at DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP,
  reviewed_at DATETIME NULL,
  approved_at DATETIME NULL,
  activated_at DATETIME NULL,
  retired_at DATETIME NULL,
  PRIMARY KEY (id),
  UNIQUE KEY uq_dzrs_version (version_code),
  UNIQUE KEY uq_dzrs_active_slot (active_slot),
  UNIQUE KEY uq_dzrs_id_psgc (id, psgc_dataset_version_id),
  KEY idx_dzrs_psgc_status (psgc_dataset_version_id, status),
  KEY idx_dzrs_created_by (created_by),
  KEY idx_dzrs_reviewed_by (reviewed_by),
  KEY idx_dzrs_approved_by (approved_by),
  KEY idx_dzrs_activated_by (activated_by),
  KEY idx_dzrs_retired_by (retired_by),
  CONSTRAINT chk_dzrs_active_slot CHECK (
    active_slot IS NULL OR active_slot = 1
  ),
  CONSTRAINT chk_dzrs_active_status CHECK (
    (status = 'active' AND active_slot IS NOT NULL AND active_slot = 1)
    OR (status <> 'active' AND active_slot IS NULL)
  ),
  CONSTRAINT fk_dzrs_psgc FOREIGN KEY (psgc_dataset_version_id)
    REFERENCES psgc_dataset_versions (id) ON DELETE RESTRICT ON UPDATE RESTRICT,
  CONSTRAINT fk_dzrs_created_by FOREIGN KEY (created_by)
    REFERENCES users (id) ON DELETE RESTRICT ON UPDATE RESTRICT,
  CONSTRAINT fk_dzrs_reviewed_by FOREIGN KEY (reviewed_by)
    REFERENCES users (id) ON DELETE RESTRICT ON UPDATE RESTRICT,
  CONSTRAINT fk_dzrs_approved_by FOREIGN KEY (approved_by)
    REFERENCES users (id) ON DELETE RESTRICT ON UPDATE RESTRICT,
  CONSTRAINT fk_dzrs_activated_by FOREIGN KEY (activated_by)
    REFERENCES users (id) ON DELETE RESTRICT ON UPDATE RESTRICT,
  CONSTRAINT fk_dzrs_retired_by FOREIGN KEY (retired_by)
    REFERENCES users (id) ON DELETE RESTRICT ON UPDATE RESTRICT
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

CREATE TABLE IF NOT EXISTS delivery_zone_rule_set_events (
  id BIGINT UNSIGNED NOT NULL AUTO_INCREMENT,
  rule_set_id BIGINT UNSIGNED NOT NULL,
  event_type ENUM('created','value_changed','reviewed','approved','activated','retired') NOT NULL,
  change_key VARCHAR(160) NOT NULL,
  previous_value TEXT NULL,
  new_value TEXT NOT NULL,
  admin_user_id INT UNSIGNED NOT NULL,
  reason VARCHAR(1000) NOT NULL,
  request_key VARCHAR(80) NOT NULL,
  occurred_at DATETIME NOT NULL,
  PRIMARY KEY (id),
  UNIQUE KEY uq_dzrse_request (request_key),
  KEY idx_dzrse_rule_time (rule_set_id, occurred_at, id),
  KEY idx_dzrse_admin_time (admin_user_id, occurred_at),
  CONSTRAINT fk_dzrse_rule FOREIGN KEY (rule_set_id)
    REFERENCES delivery_zone_rule_sets (id) ON DELETE RESTRICT ON UPDATE RESTRICT,
  CONSTRAINT fk_dzrse_admin FOREIGN KEY (admin_user_id)
    REFERENCES users (id) ON DELETE RESTRICT ON UPDATE RESTRICT
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

CREATE TABLE IF NOT EXISTS delivery_zone_rates (
  rule_set_id BIGINT UNSIGNED NOT NULL,
  zone_code ENUM('nearby','same_region','other_regions','inter_island_distant') NOT NULL,
  fee DECIMAL(10,2) NOT NULL,
  created_at DATETIME NOT NULL,
  PRIMARY KEY (rule_set_id, zone_code),
  UNIQUE KEY uq_dzr_rule_zone_fee (rule_set_id, zone_code, fee),
  KEY idx_dzr_zone_fee (zone_code, fee),
  CONSTRAINT chk_dzr_fee CHECK (fee > 0),
  CONSTRAINT fk_dzr_rule FOREIGN KEY (rule_set_id)
    REFERENCES delivery_zone_rule_sets (id) ON DELETE RESTRICT ON UPDATE RESTRICT
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

CREATE TABLE IF NOT EXISTS delivery_zone_pair_overrides (
  rule_set_id BIGINT UNSIGNED NOT NULL,
  psgc_dataset_version_id BIGINT UNSIGNED NOT NULL,
  origin_locality_entity_id BIGINT UNSIGNED NOT NULL,
  destination_locality_entity_id BIGINT UNSIGNED NOT NULL,
  zone_code ENUM('inter_island_distant') NOT NULL,
  rationale VARCHAR(1000) NOT NULL,
  reviewed_by INT UNSIGNED NOT NULL,
  reviewed_at DATETIME NOT NULL,
  PRIMARY KEY (rule_set_id, origin_locality_entity_id, destination_locality_entity_id),
  KEY idx_dzpo_rules_psgc (rule_set_id, psgc_dataset_version_id),
  KEY idx_dzpo_origin (psgc_dataset_version_id, origin_locality_entity_id),
  KEY idx_dzpo_destination (psgc_dataset_version_id, destination_locality_entity_id),
  KEY idx_dzpo_reviewer (reviewed_by),
  CONSTRAINT chk_dzpo_different_localities CHECK (
    origin_locality_entity_id <> destination_locality_entity_id
  ),
  CONSTRAINT fk_dzpo_rules_psgc FOREIGN KEY (rule_set_id, psgc_dataset_version_id)
    REFERENCES delivery_zone_rule_sets (id, psgc_dataset_version_id)
    ON DELETE RESTRICT ON UPDATE RESTRICT,
  CONSTRAINT fk_dzpo_origin FOREIGN KEY (psgc_dataset_version_id, origin_locality_entity_id)
    REFERENCES locality_versions (dataset_version_id, entity_id)
    ON DELETE RESTRICT ON UPDATE RESTRICT,
  CONSTRAINT fk_dzpo_destination FOREIGN KEY (psgc_dataset_version_id, destination_locality_entity_id)
    REFERENCES locality_versions (dataset_version_id, entity_id)
    ON DELETE RESTRICT ON UPDATE RESTRICT,
  CONSTRAINT fk_dzpo_reviewer FOREIGN KEY (reviewed_by)
    REFERENCES users (id) ON DELETE RESTRICT ON UPDATE RESTRICT
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

-- No ruleset or rate rows are seeded: an administrator must explicitly create,
-- review, approve, and activate a version against a reviewed PSGC edition.
-- Required operational amounts: nearby 50.00, same_region 70.00,
-- other_regions 90.00, inter_island_distant 120.00 (PHP).

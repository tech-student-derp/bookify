-- Bookify Phase 1: versioned Philippine Standard Geographic Code foundation.
-- Additive only. Importing and approving a dataset is a separate CLI workflow.
-- Do not apply to the live database until reviewed and backed up.

CREATE TABLE IF NOT EXISTS psgc_dataset_versions (
  id BIGINT UNSIGNED NOT NULL AUTO_INCREMENT,
  edition_code VARCHAR(40) NOT NULL,
  release_name VARCHAR(255) NOT NULL,
  release_date DATE NULL,
  as_of_date DATE NULL,
  source_url VARCHAR(1000) NOT NULL,
  source_filename VARCHAR(255) NOT NULL,
  source_sha256 CHAR(64) NOT NULL,
  imported_by INT UNSIGNED NULL,
  imported_at DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP,
  approved_by INT UNSIGNED NULL,
  approved_at DATETIME NULL,
  activated_by INT UNSIGNED NULL,
  activated_at DATETIME NULL,
  retired_by INT UNSIGNED NULL,
  retired_at DATETIME NULL,
  status ENUM('staged','reviewing','approved','active','retired','rejected') NOT NULL DEFAULT 'staged',
  record_count INT UNSIGNED NOT NULL DEFAULT 0,
  validation_summary LONGTEXT NULL,
  active_slot TINYINT GENERATED ALWAYS AS (IF(status = 'active', 1, NULL)) PERSISTENT,
  PRIMARY KEY (id),
  UNIQUE KEY uq_psgc_dataset_edition (edition_code),
  UNIQUE KEY uq_psgc_dataset_sha256 (source_sha256),
  UNIQUE KEY uq_psgc_dataset_single_active (active_slot),
  KEY idx_psgc_dataset_status_date (status, release_date),
  CONSTRAINT fk_psgc_dataset_importer
    FOREIGN KEY (imported_by) REFERENCES users (id) ON DELETE SET NULL,
  CONSTRAINT fk_psgc_dataset_approver
    FOREIGN KEY (approved_by) REFERENCES users (id) ON DELETE SET NULL,
  CONSTRAINT fk_psgc_dataset_activator
    FOREIGN KEY (activated_by) REFERENCES users (id) ON DELETE SET NULL,
  CONSTRAINT fk_psgc_dataset_retire_actor
    FOREIGN KEY (retired_by) REFERENCES users (id) ON DELETE SET NULL
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

CREATE TABLE IF NOT EXISTS locality_entities (
  id BIGINT UNSIGNED NOT NULL AUTO_INCREMENT,
  geographic_level ENUM(
    'region','province','city_municipality','sub_municipality','barangay','special_area'
  ) NOT NULL,
  status ENUM('pending_review','active','retired') NOT NULL DEFAULT 'pending_review',
  created_at DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP,
  updated_at DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP ON UPDATE CURRENT_TIMESTAMP,
  retired_at DATETIME NULL,
  PRIMARY KEY (id),
  KEY idx_locality_entities_status_level (status, geographic_level)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

CREATE TABLE IF NOT EXISTS locality_versions (
  id BIGINT UNSIGNED NOT NULL AUTO_INCREMENT,
  dataset_version_id BIGINT UNSIGNED NOT NULL,
  entity_id BIGINT UNSIGNED NULL,
  psgc_code VARCHAR(20) NOT NULL,
  name VARCHAR(200) NOT NULL,
  geographic_level ENUM(
    'region','province','city_municipality','sub_municipality','barangay','special_area'
  ) NOT NULL,
  parent_version_id BIGINT UNSIGNED NULL,
  mapping_status ENUM('pending_review','reviewed') NOT NULL DEFAULT 'pending_review',
  PRIMARY KEY (id),
  UNIQUE KEY uq_locality_version_code (dataset_version_id, psgc_code),
  UNIQUE KEY uq_locality_version_entity (dataset_version_id, entity_id),
  UNIQUE KEY uq_locality_version_id_dataset (dataset_version_id, id),
  KEY idx_locality_version_parent_level (dataset_version_id, parent_version_id, geographic_level),
  KEY idx_locality_version_entity (entity_id, dataset_version_id),
  CONSTRAINT fk_locality_version_dataset
    FOREIGN KEY (dataset_version_id) REFERENCES psgc_dataset_versions (id) ON DELETE RESTRICT,
  CONSTRAINT fk_locality_version_entity
    FOREIGN KEY (entity_id) REFERENCES locality_entities (id) ON DELETE RESTRICT,
  CONSTRAINT fk_locality_version_parent
    FOREIGN KEY (dataset_version_id, parent_version_id)
    REFERENCES locality_versions (dataset_version_id, id) ON DELETE RESTRICT
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

CREATE TABLE IF NOT EXISTS locality_continuity_reviews (
  id BIGINT UNSIGNED NOT NULL AUTO_INCREMENT,
  from_dataset_version_id BIGINT UNSIGNED NOT NULL,
  to_dataset_version_id BIGINT UNSIGNED NOT NULL,
  from_entity_id BIGINT UNSIGNED NOT NULL,
  to_entity_id BIGINT UNSIGNED NULL,
  relationship ENUM('renamed','code_changed','reparented','merged_into','split_into','retired') NOT NULL,
  rationale TEXT NOT NULL,
  review_status ENUM('pending','approved','rejected') NOT NULL DEFAULT 'pending',
  reviewed_by INT UNSIGNED NULL,
  reviewed_at DATETIME NULL,
  created_at DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP,
  PRIMARY KEY (id),
  KEY idx_locality_continuity_target (to_dataset_version_id, review_status),
  KEY idx_locality_continuity_source (from_entity_id, to_dataset_version_id),
  KEY idx_locality_continuity_destination (to_entity_id, to_dataset_version_id),
  CONSTRAINT fk_locality_continuity_from_version
    FOREIGN KEY (from_dataset_version_id) REFERENCES psgc_dataset_versions (id) ON DELETE RESTRICT,
  CONSTRAINT fk_locality_continuity_to_version
    FOREIGN KEY (to_dataset_version_id) REFERENCES psgc_dataset_versions (id) ON DELETE RESTRICT,
  CONSTRAINT fk_locality_continuity_from_entity
    FOREIGN KEY (from_entity_id) REFERENCES locality_entities (id) ON DELETE RESTRICT,
  CONSTRAINT fk_locality_continuity_to_entity
    FOREIGN KEY (to_entity_id) REFERENCES locality_entities (id) ON DELETE RESTRICT,
  CONSTRAINT fk_locality_continuity_reviewer
    FOREIGN KEY (reviewed_by) REFERENCES users (id) ON DELETE SET NULL
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

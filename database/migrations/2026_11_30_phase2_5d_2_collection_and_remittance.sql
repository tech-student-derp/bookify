-- Bookify Phase 2.5D.2: collection evidence, paid-component allocations,
-- driver remittance, discrepancy cases, and reconciliation history.
-- Requires 2.5D.1, Phase 2.5B, and Phase 2.5C. InnoDB / MariaDB 10.4.32.

CREATE TABLE IF NOT EXISTS shipment_cod_collection_events (
  id BIGINT UNSIGNED NOT NULL AUTO_INCREMENT,
  shipment_id BIGINT UNSIGNED NOT NULL,
  assignment_id BIGINT UNSIGNED NOT NULL,
  collector_driver_user_id INT UNSIGNED NOT NULL,
  recorded_by_user_id INT UNSIGNED NOT NULL,
  collector_driver_name_snapshot VARCHAR(201) NOT NULL,
  recorded_by_name_snapshot VARCHAR(201) NOT NULL,
  recorded_by_capability ENUM('delivery_driver','cash_handler','delivery_dispatcher') NULL,
  cash_handler_assignment_id BIGINT UNSIGNED NULL,
  outcome ENUM('collected','partial','refused','no_collection','discrepancy') NOT NULL,
  amount_collected DECIMAL(10,2) NOT NULL,
  reason VARCHAR(1000) NULL,
  idempotency_key VARCHAR(80) NOT NULL,
  collected_at DATETIME NOT NULL,
  created_at DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP,
  PRIMARY KEY (id),
  UNIQUE KEY uq_scce_idempotency (idempotency_key),
  UNIQUE KEY uq_scce_id_shipment (id, shipment_id),
  UNIQUE KEY uq_scce_id_shipment_driver (id, shipment_id, collector_driver_user_id),
  KEY idx_scce_assignment_driver (assignment_id, shipment_id, collector_driver_user_id),
  KEY idx_scce_recorder_capability (recorded_by_user_id, recorded_by_capability),
  KEY idx_scce_cash_assignment_recorder (cash_handler_assignment_id, shipment_id, recorded_by_user_id),
  KEY idx_scce_shipment_collected (shipment_id, collected_at),
  KEY idx_scce_recorder_collected (recorded_by_user_id, collected_at),
  CONSTRAINT chk_scce_amount CHECK (amount_collected >= 0 AND ((outcome IN ('refused','no_collection') AND amount_collected = 0) OR outcome NOT IN ('refused','no_collection'))),
  CONSTRAINT chk_scce_partial_disabled CHECK (outcome <> 'partial'),
  CONSTRAINT chk_scce_recorder CHECK (
    (recorded_by_capability = 'cash_handler' AND cash_handler_assignment_id IS NOT NULL)
    OR (recorded_by_capability IS NULL AND cash_handler_assignment_id IS NULL)
  ),
  CONSTRAINT fk_scce_account FOREIGN KEY (shipment_id)
    REFERENCES shipment_cod_accounts (shipment_id) ON DELETE RESTRICT ON UPDATE RESTRICT,
  CONSTRAINT fk_scce_assignment_driver FOREIGN KEY (assignment_id, shipment_id, collector_driver_user_id)
    REFERENCES shipment_assignments (id, shipment_id, driver_user_id) ON DELETE RESTRICT ON UPDATE RESTRICT,
  CONSTRAINT fk_scce_recorder_capability FOREIGN KEY (recorded_by_user_id, recorded_by_capability)
    REFERENCES delivery_staff_capabilities (user_id, capability) ON DELETE RESTRICT ON UPDATE RESTRICT,
  CONSTRAINT fk_scce_cash_handler_assignment FOREIGN KEY (cash_handler_assignment_id, shipment_id, recorded_by_user_id)
    REFERENCES shipment_cod_cash_handler_assignments (id, shipment_id, cash_handler_user_id) ON DELETE RESTRICT ON UPDATE RESTRICT,
  CONSTRAINT fk_scce_recorder FOREIGN KEY (recorded_by_user_id)
    REFERENCES users (id) ON DELETE RESTRICT ON UPDATE RESTRICT
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

CREATE TABLE IF NOT EXISTS shipment_cod_collection_allocations (
  id BIGINT UNSIGNED NOT NULL AUTO_INCREMENT,
  collection_event_id BIGINT UNSIGNED NOT NULL,
  shipment_id BIGINT UNSIGNED NOT NULL,
  order_item_id BIGINT UNSIGNED NULL,
  component_type ENUM('book_price','delivery_fee') NOT NULL,
  component_key VARCHAR(64) NOT NULL,
  amount_paid DECIMAL(10,2) NOT NULL,
  currency CHAR(3) CHARACTER SET ascii NOT NULL,
  allocated_at DATETIME NOT NULL,
  PRIMARY KEY (id),
  UNIQUE KEY uq_scca_event_component (collection_event_id, component_key),
  KEY idx_scca_event_shipment (collection_event_id, shipment_id),
  KEY idx_scca_item_shipment (order_item_id, shipment_id),
  KEY idx_scca_shipment_component (shipment_id, component_type, order_item_id),
  KEY idx_scca_shipment_currency (shipment_id, currency),
  CONSTRAINT chk_scca_component CHECK (amount_paid > 0 AND ((component_type = 'book_price' AND order_item_id IS NOT NULL) OR (component_type = 'delivery_fee' AND order_item_id IS NULL))),
  CONSTRAINT fk_scca_collection FOREIGN KEY (collection_event_id, shipment_id)
    REFERENCES shipment_cod_collection_events (id, shipment_id) ON DELETE RESTRICT ON UPDATE RESTRICT,
  CONSTRAINT fk_scca_item FOREIGN KEY (order_item_id, shipment_id)
    REFERENCES order_items (id, shipment_id) ON DELETE RESTRICT ON UPDATE RESTRICT,
  CONSTRAINT fk_scca_shipment_currency FOREIGN KEY (shipment_id, currency)
    REFERENCES order_shipments (id, currency) ON DELETE RESTRICT ON UPDATE RESTRICT
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

CREATE TABLE IF NOT EXISTS cod_remittance_batches (
  id BIGINT UNSIGNED NOT NULL AUTO_INCREMENT,
  driver_user_id INT UNSIGNED NOT NULL,
  driver_capability ENUM('delivery_driver','cash_handler','delivery_dispatcher') NOT NULL DEFAULT 'delivery_driver',
  declared_amount DECIMAL(10,2) NOT NULL,
  received_amount DECIMAL(10,2) NULL,
  currency CHAR(3) CHARACTER SET ascii NOT NULL DEFAULT 'PHP',
  status ENUM('submitted','reconciliation_pending','reconciled','discrepancy','void') NOT NULL DEFAULT 'submitted',
  submitted_at DATETIME NOT NULL,
  submitted_by_user_id INT UNSIGNED NOT NULL,
  submitted_by_capability ENUM('delivery_driver','cash_handler','delivery_dispatcher') NULL,
  driver_name_snapshot VARCHAR(201) NOT NULL,
  submitted_by_name_snapshot VARCHAR(201) NOT NULL,
  submitted_by_role_snapshot VARCHAR(32) NOT NULL,
  received_by INT UNSIGNED NULL,
  received_at DATETIME NULL,
  reviewed_by INT UNSIGNED NULL,
  reviewed_at DATETIME NULL,
  request_key VARCHAR(80) NOT NULL,
  created_at DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP,
  updated_at DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP ON UPDATE CURRENT_TIMESTAMP,
  PRIMARY KEY (id),
  UNIQUE KEY uq_crb_request (request_key),
  UNIQUE KEY uq_crb_id_driver (id, driver_user_id),
  UNIQUE KEY uq_crb_id_submitter (id, submitted_by_user_id),
  UNIQUE KEY uq_crb_id_submitter_capability (id, submitted_by_user_id, submitted_by_capability),
  KEY idx_crb_driver_capability (driver_user_id, driver_capability),
  KEY idx_crb_submitter_capability (submitted_by_user_id, submitted_by_capability),
  KEY idx_crb_driver_submitted (driver_user_id, submitted_at),
  KEY idx_crb_status_submitted (status, submitted_at),
  KEY idx_crb_submitter_submitted (submitted_by_user_id, submitted_at),
  KEY idx_crb_received_by (received_by, received_at),
  KEY idx_crb_reviewed_by (reviewed_by, reviewed_at),
  CONSTRAINT chk_crb_driver_capability CHECK (driver_capability = 'delivery_driver'),
  CONSTRAINT chk_crb_submitter_capability CHECK (submitted_by_capability IS NULL OR submitted_by_capability = 'cash_handler'),
  CONSTRAINT chk_crb_amounts CHECK (declared_amount >= 0 AND (received_amount IS NULL OR received_amount >= 0)),
  CONSTRAINT chk_crb_received_pair CHECK ((received_by IS NULL AND received_at IS NULL) OR (received_by IS NOT NULL AND received_at IS NOT NULL)),
  CONSTRAINT chk_crb_reviewed_pair CHECK ((reviewed_by IS NULL AND reviewed_at IS NULL) OR (reviewed_by IS NOT NULL AND reviewed_at IS NOT NULL)),
  CONSTRAINT fk_crb_driver_capability FOREIGN KEY (driver_user_id, driver_capability)
    REFERENCES delivery_staff_capabilities (user_id, capability) ON DELETE RESTRICT ON UPDATE RESTRICT,
  CONSTRAINT fk_crb_driver FOREIGN KEY (driver_user_id)
    REFERENCES users (id) ON DELETE RESTRICT ON UPDATE RESTRICT,
  CONSTRAINT fk_crb_submitter_capability FOREIGN KEY (submitted_by_user_id, submitted_by_capability)
    REFERENCES delivery_staff_capabilities (user_id, capability) ON DELETE RESTRICT ON UPDATE RESTRICT,
  CONSTRAINT fk_crb_submitter FOREIGN KEY (submitted_by_user_id)
    REFERENCES users (id) ON DELETE RESTRICT ON UPDATE RESTRICT,
  CONSTRAINT fk_crb_received_by FOREIGN KEY (received_by)
    REFERENCES users (id) ON DELETE RESTRICT ON UPDATE RESTRICT,
  CONSTRAINT fk_crb_reviewed_by FOREIGN KEY (reviewed_by)
    REFERENCES users (id) ON DELETE RESTRICT ON UPDATE RESTRICT
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

CREATE TABLE IF NOT EXISTS cod_remittance_allocations (
  id BIGINT UNSIGNED NOT NULL AUTO_INCREMENT,
  batch_id BIGINT UNSIGNED NOT NULL,
  collection_event_id BIGINT UNSIGNED NOT NULL,
  shipment_id BIGINT UNSIGNED NOT NULL,
  driver_user_id INT UNSIGNED NOT NULL,
  cash_handler_assignment_id BIGINT UNSIGNED NULL,
  submitted_by_user_id INT UNSIGNED NOT NULL,
  submitted_by_capability ENUM('delivery_driver','cash_handler','delivery_dispatcher') NULL,
  amount_allocated DECIMAL(10,2) NOT NULL,
  idempotency_key VARCHAR(80) NOT NULL,
  created_at DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP,
  PRIMARY KEY (id),
  UNIQUE KEY uq_cra_idempotency (idempotency_key),
  UNIQUE KEY uq_cra_batch_collection (batch_id, collection_event_id),
  KEY idx_cra_batch_driver (batch_id, driver_user_id),
  KEY idx_cra_event_shipment_driver (collection_event_id, shipment_id, driver_user_id),
  KEY idx_cra_batch_submitter (batch_id, submitted_by_user_id),
  KEY idx_cra_batch_submitter_cap (batch_id, submitted_by_user_id, submitted_by_capability),
  KEY idx_cra_handler_assignment (cash_handler_assignment_id, shipment_id, submitted_by_user_id),
  CONSTRAINT chk_cra_amount CHECK (amount_allocated > 0),
  CONSTRAINT chk_cra_handler_pair CHECK ((submitted_by_capability = 'cash_handler' AND cash_handler_assignment_id IS NOT NULL) OR (submitted_by_capability IS NULL AND cash_handler_assignment_id IS NULL)),
  CONSTRAINT fk_cra_batch_driver FOREIGN KEY (batch_id, driver_user_id)
    REFERENCES cod_remittance_batches (id, driver_user_id) ON DELETE RESTRICT ON UPDATE RESTRICT,
  CONSTRAINT fk_cra_batch_submitter FOREIGN KEY (batch_id, submitted_by_user_id)
    REFERENCES cod_remittance_batches (id, submitted_by_user_id) ON DELETE RESTRICT ON UPDATE RESTRICT,
  CONSTRAINT fk_cra_batch_submitter_capability FOREIGN KEY (batch_id, submitted_by_user_id, submitted_by_capability)
    REFERENCES cod_remittance_batches (id, submitted_by_user_id, submitted_by_capability) ON DELETE RESTRICT ON UPDATE RESTRICT,
  CONSTRAINT fk_cra_collection_driver FOREIGN KEY (collection_event_id, shipment_id, driver_user_id)
    REFERENCES shipment_cod_collection_events (id, shipment_id, collector_driver_user_id) ON DELETE RESTRICT ON UPDATE RESTRICT,
  CONSTRAINT fk_cra_handler_assignment FOREIGN KEY (cash_handler_assignment_id, shipment_id, submitted_by_user_id)
    REFERENCES shipment_cod_cash_handler_assignments (id, shipment_id, cash_handler_user_id) ON DELETE RESTRICT ON UPDATE RESTRICT
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

CREATE TABLE IF NOT EXISTS shipment_cod_discrepancy_cases (
  id BIGINT UNSIGNED NOT NULL AUTO_INCREMENT,
  scope ENUM('collection','remittance_batch') NOT NULL,
  shipment_id BIGINT UNSIGNED NULL,
  collection_event_id BIGINT UNSIGNED NULL,
  batch_id BIGINT UNSIGNED NULL,
  expected_amount DECIMAL(10,2) NOT NULL,
  actual_amount DECIMAL(10,2) NOT NULL,
  variance_amount DECIMAL(10,2) NOT NULL,
  status ENUM('open','resolved') NOT NULL DEFAULT 'open',
  active_slot TINYINT NULL DEFAULT 1,
  opened_by INT UNSIGNED NOT NULL,
  opened_at DATETIME NOT NULL,
  resolved_by INT UNSIGNED NULL,
  resolved_at DATETIME NULL,
  resolution_reason VARCHAR(1000) NULL,
  PRIMARY KEY (id),
  UNIQUE KEY uq_scdc_collection_active (collection_event_id, active_slot),
  UNIQUE KEY uq_scdc_batch_active (batch_id, active_slot),
  KEY idx_scdc_collection_shipment (collection_event_id, shipment_id),
  KEY idx_scdc_batch (batch_id),
  KEY idx_scdc_opened (opened_by, opened_at),
  KEY idx_scdc_resolved (resolved_by, resolved_at),
  CONSTRAINT chk_scdc_scope CHECK (((scope = 'collection') AND shipment_id IS NOT NULL AND collection_event_id IS NOT NULL AND batch_id IS NULL) OR ((scope = 'remittance_batch') AND shipment_id IS NULL AND collection_event_id IS NULL AND batch_id IS NOT NULL)),
  CONSTRAINT chk_scdc_variance CHECK (variance_amount = actual_amount - expected_amount),
  CONSTRAINT chk_scdc_state CHECK ((status = 'open' AND active_slot = 1 AND resolved_by IS NULL AND resolved_at IS NULL) OR (status = 'resolved' AND active_slot IS NULL AND resolved_by IS NOT NULL AND resolved_at IS NOT NULL AND resolution_reason IS NOT NULL)),
  CONSTRAINT fk_scdc_collection FOREIGN KEY (collection_event_id, shipment_id)
    REFERENCES shipment_cod_collection_events (id, shipment_id) ON DELETE RESTRICT ON UPDATE RESTRICT,
  CONSTRAINT fk_scdc_batch FOREIGN KEY (batch_id)
    REFERENCES cod_remittance_batches (id) ON DELETE RESTRICT ON UPDATE RESTRICT,
  CONSTRAINT fk_scdc_opened_by FOREIGN KEY (opened_by)
    REFERENCES users (id) ON DELETE RESTRICT ON UPDATE RESTRICT,
  CONSTRAINT fk_scdc_resolved_by FOREIGN KEY (resolved_by)
    REFERENCES users (id) ON DELETE RESTRICT ON UPDATE RESTRICT
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

CREATE TABLE IF NOT EXISTS shipment_cod_discrepancy_events (
  id BIGINT UNSIGNED NOT NULL AUTO_INCREMENT,
  discrepancy_case_id BIGINT UNSIGNED NOT NULL,
  event_type ENUM('opened','updated','resolved','reopened') NOT NULL,
  from_status ENUM('open','resolved') NULL,
  to_status ENUM('open','resolved') NOT NULL,
  expected_amount DECIMAL(10,2) NOT NULL,
  actual_amount DECIMAL(10,2) NOT NULL,
  variance_amount DECIMAL(10,2) NOT NULL,
  actor_user_id INT UNSIGNED NOT NULL,
  actor_role_snapshot VARCHAR(32) NOT NULL,
  reason VARCHAR(1000) NOT NULL,
  resolution_reference VARCHAR(160) NULL,
  request_key VARCHAR(80) NOT NULL,
  occurred_at DATETIME NOT NULL,
  PRIMARY KEY (id),
  UNIQUE KEY uq_scde_request (request_key),
  KEY idx_scde_case_time (discrepancy_case_id, occurred_at, id),
  KEY idx_scde_actor_time (actor_user_id, occurred_at),
  CONSTRAINT chk_scde_variance CHECK (variance_amount = actual_amount - expected_amount),
  CONSTRAINT fk_scde_case FOREIGN KEY (discrepancy_case_id)
    REFERENCES shipment_cod_discrepancy_cases (id) ON DELETE RESTRICT ON UPDATE RESTRICT,
  CONSTRAINT fk_scde_actor FOREIGN KEY (actor_user_id)
    REFERENCES users (id) ON DELETE RESTRICT ON UPDATE RESTRICT
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

CREATE TABLE IF NOT EXISTS cod_reconciliation_events (
  id BIGINT UNSIGNED NOT NULL AUTO_INCREMENT,
  batch_id BIGINT UNSIGNED NOT NULL,
  actor_user_id INT UNSIGNED NOT NULL,
  event_type ENUM('batch_submitted','cash_received','batch_reconciled','batch_voided') NOT NULL,
  from_status ENUM('submitted','reconciliation_pending','reconciled','discrepancy','void') NULL,
  to_status ENUM('submitted','reconciliation_pending','reconciled','discrepancy','void') NOT NULL,
  actor_role_snapshot VARCHAR(32) NOT NULL,
  expected_amount DECIMAL(10,2) NOT NULL,
  received_amount DECIMAL(10,2) NULL,
  variance_amount DECIMAL(10,2) NULL,
  reason VARCHAR(1000) NOT NULL,
  request_key VARCHAR(80) NOT NULL,
  finalized_slot TINYINT NULL,
  occurred_at DATETIME NOT NULL,
  PRIMARY KEY (id),
  UNIQUE KEY uq_cre_request (request_key),
  UNIQUE KEY uq_cre_batch_finalized (batch_id, finalized_slot),
  KEY idx_cre_batch_time (batch_id, occurred_at),
  KEY idx_cre_actor_time (actor_user_id, occurred_at),
  CONSTRAINT chk_cre_variance CHECK ((received_amount IS NULL AND variance_amount IS NULL AND event_type = 'batch_submitted') OR (received_amount IS NOT NULL AND variance_amount = received_amount - expected_amount)),
  CONSTRAINT chk_cre_final CHECK (finalized_slot IS NULL OR (finalized_slot = 1 AND event_type IN ('batch_reconciled','batch_voided'))),
  CONSTRAINT fk_cre_batch FOREIGN KEY (batch_id)
    REFERENCES cod_remittance_batches (id) ON DELETE RESTRICT ON UPDATE RESTRICT,
  CONSTRAINT fk_cre_actor FOREIGN KEY (actor_user_id)
    REFERENCES users (id) ON DELETE RESTRICT ON UPDATE RESTRICT
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

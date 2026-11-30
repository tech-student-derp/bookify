-- Bookify Phase 2.5D.1: COD accounts, adjustment ledger, and required item event parent.
-- Requires Phase 2.5B and Phase 2.5C. MariaDB 10.4.32 / InnoDB.
-- The item fulfillment event table was specified in Phase 2.1 but is absent from B/C;
-- this additive prerequisite is included because automatic decline adjustments must
-- reference an immutable source event. No historical rows are synthesized.

CREATE TABLE IF NOT EXISTS order_item_fulfillment_events (
  id BIGINT UNSIGNED NOT NULL AUTO_INCREMENT,
  order_item_id BIGINT UNSIGNED NOT NULL,
  order_id BIGINT UNSIGNED NOT NULL,
  shipment_id BIGINT UNSIGNED NOT NULL,
  from_fulfillment_status ENUM('pending','confirmed','declined','dispatched','access_granted') NULL,
  to_fulfillment_status ENUM('pending','confirmed','declined','dispatched','access_granted') NOT NULL,
  actor_user_id INT UNSIGNED NOT NULL,
  actor_role_snapshot VARCHAR(32) NOT NULL,
  actor_name_snapshot VARCHAR(201) NULL,
  reason VARCHAR(1000) NOT NULL,
  request_key VARCHAR(80) NOT NULL,
  occurred_at DATETIME NOT NULL,
  PRIMARY KEY (id),
  UNIQUE KEY uq_oife_request (request_key),
  UNIQUE KEY uq_oife_id_item_shipment (id, order_item_id, shipment_id),
  KEY idx_oife_item_timeline (order_item_id, occurred_at, id),
  KEY idx_oife_shipment_timeline (shipment_id, occurred_at, id),
  KEY idx_oife_order_item_shipment (order_item_id, order_id, shipment_id),
  KEY idx_oife_actor_time (actor_user_id, occurred_at),
  CONSTRAINT chk_oife_status_change CHECK (from_fulfillment_status IS NULL OR from_fulfillment_status <> to_fulfillment_status),
  CONSTRAINT fk_oife_item_order_shipment FOREIGN KEY (order_item_id, order_id, shipment_id)
    REFERENCES order_items (id, order_id, shipment_id) ON DELETE RESTRICT ON UPDATE RESTRICT,
  CONSTRAINT fk_oife_shipment_order FOREIGN KEY (shipment_id, order_id)
    REFERENCES order_shipments (id, order_id) ON DELETE RESTRICT ON UPDATE RESTRICT,
  CONSTRAINT fk_oife_actor FOREIGN KEY (actor_user_id)
    REFERENCES users (id) ON DELETE RESTRICT ON UPDATE RESTRICT
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

ALTER TABLE order_shipments
  ADD UNIQUE KEY uq_shipments_id_currency (id, currency);

CREATE TABLE IF NOT EXISTS shipment_cod_accounts (
  shipment_id BIGINT UNSIGNED NOT NULL,
  initial_expected_amount DECIMAL(10,2) NOT NULL,
  current_expected_amount DECIMAL(10,2) NOT NULL,
  status ENUM('awaiting_collection','partially_collected','collected_pending_remittance','remitted_pending_reconciliation','reconciled','refund_pending','discrepancy','cancelled','not_due') NOT NULL DEFAULT 'awaiting_collection',
  created_at DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP,
  updated_at DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP ON UPDATE CURRENT_TIMESTAMP,
  PRIMARY KEY (shipment_id),
  CONSTRAINT chk_scoda_amounts CHECK (initial_expected_amount >= 0 AND current_expected_amount >= 0),
  CONSTRAINT fk_scoda_shipment FOREIGN KEY (shipment_id)
    REFERENCES order_shipments (id) ON DELETE RESTRICT ON UPDATE RESTRICT
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

CREATE TABLE IF NOT EXISTS shipment_cod_cash_handler_assignments (
  id BIGINT UNSIGNED NOT NULL AUTO_INCREMENT,
  shipment_id BIGINT UNSIGNED NOT NULL,
  cash_handler_user_id INT UNSIGNED NOT NULL,
  cash_handler_name_snapshot VARCHAR(201) NOT NULL,
  cash_handler_capability ENUM('delivery_driver','cash_handler','delivery_dispatcher') NOT NULL DEFAULT 'cash_handler',
  assigned_by_admin_user_id INT UNSIGNED NOT NULL,
  assigned_at DATETIME NOT NULL,
  ended_at DATETIME NULL,
  ended_by_admin_user_id INT UNSIGNED NULL,
  end_reason VARCHAR(1000) NULL,
  active_slot TINYINT NULL DEFAULT 1,
  request_key VARCHAR(80) NOT NULL,
  created_at DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP,
  updated_at DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP ON UPDATE CURRENT_TIMESTAMP,
  PRIMARY KEY (id),
  UNIQUE KEY uq_schha_request (request_key),
  UNIQUE KEY uq_schha_id_shipment_handler (id, shipment_id, cash_handler_user_id),
  UNIQUE KEY uq_schha_shipment_handler_active (shipment_id, cash_handler_user_id, active_slot),
  KEY idx_schha_handler_active_time (cash_handler_user_id, active_slot, assigned_at),
  KEY idx_schha_handler_capability (cash_handler_user_id, cash_handler_capability),
  KEY idx_schha_shipment_time (shipment_id, assigned_at),
  KEY idx_schha_assigned_by (assigned_by_admin_user_id),
  KEY idx_schha_ended_by (ended_by_admin_user_id),
  CONSTRAINT chk_schha_capability CHECK (cash_handler_capability = 'cash_handler'),
  CONSTRAINT chk_schha_active_pair CHECK (
    (active_slot = 1 AND ended_at IS NULL AND ended_by_admin_user_id IS NULL AND end_reason IS NULL)
    OR (active_slot IS NULL AND ended_at IS NOT NULL AND ended_by_admin_user_id IS NOT NULL AND end_reason IS NOT NULL)
  ),
  CONSTRAINT fk_schha_account FOREIGN KEY (shipment_id)
    REFERENCES shipment_cod_accounts (shipment_id) ON DELETE RESTRICT ON UPDATE RESTRICT,
  CONSTRAINT fk_schha_capability FOREIGN KEY (cash_handler_user_id, cash_handler_capability)
    REFERENCES delivery_staff_capabilities (user_id, capability) ON DELETE RESTRICT ON UPDATE RESTRICT,
  CONSTRAINT fk_schha_assigned_admin FOREIGN KEY (assigned_by_admin_user_id)
    REFERENCES users (id) ON DELETE RESTRICT ON UPDATE RESTRICT,
  CONSTRAINT fk_schha_ended_admin FOREIGN KEY (ended_by_admin_user_id)
    REFERENCES users (id) ON DELETE RESTRICT ON UPDATE RESTRICT
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

CREATE TABLE IF NOT EXISTS shipment_cod_cash_handler_assignment_events (
  id BIGINT UNSIGNED NOT NULL AUTO_INCREMENT,
  assignment_id BIGINT UNSIGNED NOT NULL,
  shipment_id BIGINT UNSIGNED NOT NULL,
  cash_handler_user_id INT UNSIGNED NOT NULL,
  cash_handler_name_snapshot VARCHAR(201) NOT NULL,
  event_type ENUM('assigned','ended') NOT NULL,
  admin_user_id INT UNSIGNED NOT NULL,
  reason VARCHAR(1000) NOT NULL,
  request_key VARCHAR(80) NOT NULL,
  occurred_at DATETIME NOT NULL,
  PRIMARY KEY (id),
  UNIQUE KEY uq_schhae_request (request_key),
  KEY idx_schhae_assignment (assignment_id, shipment_id, cash_handler_user_id),
  KEY idx_schhae_shipment_time (shipment_id, occurred_at, id),
  KEY idx_schhae_handler_time (cash_handler_user_id, occurred_at),
  KEY idx_schhae_admin_time (admin_user_id, occurred_at),
  CONSTRAINT fk_schhae_assignment FOREIGN KEY (assignment_id, shipment_id, cash_handler_user_id)
    REFERENCES shipment_cod_cash_handler_assignments (id, shipment_id, cash_handler_user_id) ON DELETE RESTRICT ON UPDATE RESTRICT,
  CONSTRAINT fk_schhae_admin FOREIGN KEY (admin_user_id)
    REFERENCES users (id) ON DELETE RESTRICT ON UPDATE RESTRICT
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

CREATE TABLE IF NOT EXISTS shipment_cod_adjustments (
  id BIGINT UNSIGNED NOT NULL AUTO_INCREMENT,
  shipment_id BIGINT UNSIGNED NOT NULL,
  order_item_id BIGINT UNSIGNED NULL,
  source_fulfillment_event_id BIGINT UNSIGNED NULL,
  source_destination_revision_fee_id BIGINT UNSIGNED NULL,
  adjustment_type ENUM('reduce_due','additional_due','write_off') NOT NULL,
  amount DECIMAL(10,2) NOT NULL,
  reason VARCHAR(1000) NOT NULL,
  request_key VARCHAR(80) NOT NULL,
  status ENUM('pending_approval','approved','rejected') NOT NULL DEFAULT 'pending_approval',
  approval_mode ENUM('authorized_user','automatic_order_rule') NOT NULL DEFAULT 'authorized_user',
  created_by INT UNSIGNED NOT NULL,
  approved_by INT UNSIGNED NULL,
  created_at DATETIME NOT NULL,
  approved_at DATETIME NULL,
  rejected_at DATETIME NULL,
  PRIMARY KEY (id),
  UNIQUE KEY uq_scodadj_request (request_key),
  UNIQUE KEY uq_scodadj_id_shipment (id, shipment_id),
  UNIQUE KEY uq_scodadj_source_event_shipment (source_fulfillment_event_id, shipment_id),
  UNIQUE KEY uq_scodadj_id_shipment_source_event (id, shipment_id, source_fulfillment_event_id),
  UNIQUE KEY uq_scodadj_source_fee_shipment (source_destination_revision_fee_id, shipment_id),
  KEY idx_scodadj_shipment (shipment_id),
  KEY idx_scodadj_item_shipment (order_item_id, shipment_id),
  KEY idx_scodadj_source_event_item_shipment (source_fulfillment_event_id, order_item_id, shipment_id),
  KEY idx_scodadj_source_fee_shipment (source_destination_revision_fee_id, shipment_id),
  KEY idx_scodadj_created_by (created_by),
  KEY idx_scodadj_approved_by (approved_by),
  CONSTRAINT chk_scodadj_amount CHECK (amount > 0),
  CONSTRAINT chk_scodadj_source_shape CHECK (
    (source_fulfillment_event_id IS NULL OR order_item_id IS NOT NULL)
    AND (source_destination_revision_fee_id IS NULL OR order_item_id IS NULL)
    AND (approval_mode <> 'automatic_order_rule' OR
      (source_fulfillment_event_id IS NOT NULL AND adjustment_type = 'reduce_due' AND status = 'approved'))
  ),
  CONSTRAINT chk_scodadj_decision_fields CHECK (
    (status = 'pending_approval' AND approved_by IS NULL AND approved_at IS NULL AND rejected_at IS NULL)
    OR (status = 'approved' AND approved_at IS NOT NULL AND rejected_at IS NULL
      AND ((approval_mode = 'authorized_user' AND approved_by IS NOT NULL)
        OR (approval_mode = 'automatic_order_rule' AND approved_by IS NULL)))
    OR (status = 'rejected' AND approved_by IS NOT NULL AND approved_at IS NULL AND rejected_at IS NOT NULL)
  ),
  CONSTRAINT fk_scodadj_account FOREIGN KEY (shipment_id)
    REFERENCES shipment_cod_accounts (shipment_id) ON DELETE RESTRICT ON UPDATE RESTRICT,
  CONSTRAINT fk_scodadj_item FOREIGN KEY (order_item_id, shipment_id)
    REFERENCES order_items (id, shipment_id) ON DELETE RESTRICT ON UPDATE RESTRICT,
  CONSTRAINT fk_scodadj_source_event FOREIGN KEY (source_fulfillment_event_id, order_item_id, shipment_id)
    REFERENCES order_item_fulfillment_events (id, order_item_id, shipment_id) ON DELETE RESTRICT ON UPDATE RESTRICT,
  CONSTRAINT fk_scodadj_destination_fee FOREIGN KEY (source_destination_revision_fee_id, shipment_id)
    REFERENCES shipment_destination_revision_fees (id, shipment_id) ON DELETE RESTRICT ON UPDATE RESTRICT,
  CONSTRAINT fk_scodadj_created_by FOREIGN KEY (created_by)
    REFERENCES users (id) ON DELETE RESTRICT ON UPDATE RESTRICT,
  CONSTRAINT fk_scodadj_approved_by FOREIGN KEY (approved_by)
    REFERENCES users (id) ON DELETE RESTRICT ON UPDATE RESTRICT
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

CREATE TABLE IF NOT EXISTS shipment_cod_adjustment_events (
  id BIGINT UNSIGNED NOT NULL AUTO_INCREMENT,
  adjustment_id BIGINT UNSIGNED NOT NULL,
  shipment_id BIGINT UNSIGNED NOT NULL,
  event_type ENUM('requested','approved','rejected') NOT NULL,
  from_status ENUM('pending_approval','approved','rejected') NULL,
  to_status ENUM('pending_approval','approved','rejected') NOT NULL,
  amount_before DECIMAL(10,2) NULL,
  amount_after DECIMAL(10,2) NULL,
  finalized_slot TINYINT NULL,
  actor_user_id INT UNSIGNED NULL,
  actor_role_snapshot VARCHAR(32) NOT NULL,
  actor_name_snapshot VARCHAR(201) NULL,
  reason VARCHAR(1000) NOT NULL,
  request_key VARCHAR(80) NOT NULL,
  occurred_at DATETIME NOT NULL,
  PRIMARY KEY (id),
  UNIQUE KEY uq_scodadje_request (request_key),
  UNIQUE KEY uq_scodadje_finalized (adjustment_id, finalized_slot),
  KEY idx_scodadje_adjustment (adjustment_id, shipment_id),
  KEY idx_scodadje_shipment_time (shipment_id, occurred_at),
  KEY idx_scodadje_actor_time (actor_user_id, occurred_at),
  CONSTRAINT chk_scodadje_final CHECK (finalized_slot IS NULL OR (finalized_slot = 1 AND event_type IN ('approved','rejected'))),
  CONSTRAINT chk_scodadje_actor CHECK ((actor_user_id IS NOT NULL AND actor_role_snapshot <> 'system') OR (actor_user_id IS NULL AND actor_role_snapshot = 'system' AND event_type = 'approved')),
  CONSTRAINT fk_scodadje_adjustment FOREIGN KEY (adjustment_id, shipment_id)
    REFERENCES shipment_cod_adjustments (id, shipment_id) ON DELETE RESTRICT ON UPDATE RESTRICT,
  CONSTRAINT fk_scodadje_actor FOREIGN KEY (actor_user_id)
    REFERENCES users (id) ON DELETE RESTRICT ON UPDATE RESTRICT
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

-- Bookify Phase 2.5C.2: shipment driver assignments and lifecycle history.
-- Requires Phase 2.5C.1 and Phase 2.5B order_shipments.
-- MariaDB 10.4.32 / InnoDB. Apply after 2026_11_30_phase2_5c_1_staff_capabilities.sql.

CREATE TABLE IF NOT EXISTS shipment_assignments (
  id BIGINT UNSIGNED NOT NULL AUTO_INCREMENT,
  shipment_id BIGINT UNSIGNED NOT NULL,
  driver_user_id INT UNSIGNED NOT NULL,
  driver_name_snapshot VARCHAR(201) NOT NULL,
  driver_capability ENUM('delivery_driver','cash_handler','delivery_dispatcher') NOT NULL DEFAULT 'delivery_driver',
  assigned_by INT UNSIGNED NOT NULL,
  assigned_at DATETIME NOT NULL,
  ended_at DATETIME NULL,
  ended_by INT UNSIGNED NULL,
  end_reason VARCHAR(500) NULL,
  handoff_confirmed_by INT UNSIGNED NULL,
  handoff_confirmed_at DATETIME NULL,
  handoff_note VARCHAR(1000) NULL,
  request_key VARCHAR(80) NOT NULL,
  active_slot TINYINT NULL DEFAULT 1,
  PRIMARY KEY (id),
  UNIQUE KEY uq_sa_request (request_key),
  UNIQUE KEY uq_sa_shipment_active (shipment_id, active_slot),
  UNIQUE KEY uq_sa_id_shipment (id, shipment_id),
  UNIQUE KEY uq_sa_id_shipment_driver (id, shipment_id, driver_user_id),
  KEY idx_sa_driver_queue (driver_user_id, driver_capability, active_slot, assigned_at),
  KEY idx_sa_shipment_time (shipment_id, assigned_at),
  KEY idx_sa_assigned_by (assigned_by),
  KEY idx_sa_ended_by (ended_by),
  KEY idx_sa_handoff_by (handoff_confirmed_by),
  CONSTRAINT chk_sa_driver_capability CHECK (driver_capability = 'delivery_driver'),
  CONSTRAINT chk_sa_active_slot CHECK (active_slot IS NULL OR active_slot = 1),
  CONSTRAINT chk_sa_lifecycle_pair CHECK (
    (active_slot IS NOT NULL AND active_slot = 1 AND ended_at IS NULL
      AND ended_by IS NULL AND end_reason IS NULL)
    OR (active_slot IS NULL AND ended_at IS NOT NULL AND end_reason IS NOT NULL)
  ),
  CONSTRAINT chk_sa_handoff_pair CHECK (
    (handoff_confirmed_by IS NULL AND handoff_confirmed_at IS NULL)
    OR (handoff_confirmed_by IS NOT NULL AND handoff_confirmed_at IS NOT NULL)
  ),
  CONSTRAINT fk_sa_shipment FOREIGN KEY (shipment_id)
    REFERENCES order_shipments (id) ON DELETE RESTRICT ON UPDATE RESTRICT,
  CONSTRAINT fk_sa_driver_capability FOREIGN KEY (driver_user_id, driver_capability)
    REFERENCES delivery_staff_capabilities (user_id, capability)
    ON DELETE RESTRICT ON UPDATE RESTRICT,
  CONSTRAINT fk_sa_driver_user FOREIGN KEY (driver_user_id)
    REFERENCES users (id) ON DELETE RESTRICT ON UPDATE RESTRICT,
  CONSTRAINT fk_sa_assigned_by FOREIGN KEY (assigned_by)
    REFERENCES users (id) ON DELETE RESTRICT ON UPDATE RESTRICT,
  CONSTRAINT fk_sa_ended_by FOREIGN KEY (ended_by)
    REFERENCES users (id) ON DELETE SET NULL ON UPDATE RESTRICT,
  CONSTRAINT fk_sa_handoff_by FOREIGN KEY (handoff_confirmed_by)
    REFERENCES users (id) ON DELETE RESTRICT ON UPDATE RESTRICT
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

CREATE TABLE IF NOT EXISTS shipment_assignment_events (
  id BIGINT UNSIGNED NOT NULL AUTO_INCREMENT,
  assignment_id BIGINT UNSIGNED NOT NULL,
  shipment_id BIGINT UNSIGNED NOT NULL,
  prior_assignment_id BIGINT UNSIGNED NULL,
  event_type ENUM('assigned','ended','custody_handoff_confirmed') NOT NULL,
  actor_user_id INT UNSIGNED NOT NULL,
  actor_role_snapshot VARCHAR(32) NOT NULL,
  actor_name_snapshot VARCHAR(201) NULL,
  reason VARCHAR(1000) NOT NULL,
  request_key VARCHAR(80) NOT NULL,
  occurred_at DATETIME NOT NULL,
  PRIMARY KEY (id),
  UNIQUE KEY uq_sae_request (request_key),
  KEY idx_sae_assignment (assignment_id, shipment_id),
  KEY idx_sae_prior_assignment (prior_assignment_id, shipment_id),
  KEY idx_sae_shipment_time (shipment_id, occurred_at, id),
  KEY idx_sae_actor_time (actor_user_id, occurred_at),
  CONSTRAINT fk_sae_assignment FOREIGN KEY (assignment_id, shipment_id)
    REFERENCES shipment_assignments (id, shipment_id) ON DELETE RESTRICT ON UPDATE RESTRICT,
  CONSTRAINT fk_sae_prior_assignment FOREIGN KEY (prior_assignment_id, shipment_id)
    REFERENCES shipment_assignments (id, shipment_id) ON DELETE RESTRICT ON UPDATE RESTRICT,
  CONSTRAINT fk_sae_actor FOREIGN KEY (actor_user_id)
    REFERENCES users (id) ON DELETE RESTRICT ON UPDATE RESTRICT
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

CREATE TABLE IF NOT EXISTS shipment_status_history (
  id BIGINT UNSIGNED NOT NULL AUTO_INCREMENT,
  shipment_id BIGINT UNSIGNED NOT NULL,
  order_id BIGINT UNSIGNED NOT NULL,
  from_status ENUM('pending_seller_confirmation','seller_confirmed','preparing_package','ready_for_pickup','driver_assigned','picked_up','in_transit','out_for_delivery','delivery_exception','return_to_sender','delivered','cancelled','returned_to_origin') NULL,
  to_status ENUM('pending_seller_confirmation','seller_confirmed','preparing_package','ready_for_pickup','driver_assigned','picked_up','in_transit','out_for_delivery','delivery_exception','return_to_sender','delivered','cancelled','returned_to_origin') NOT NULL,
  actor_user_id INT UNSIGNED NULL,
  actor_role_snapshot VARCHAR(32) NOT NULL,
  actor_name_snapshot VARCHAR(201) NULL,
  reason VARCHAR(1000) NULL,
  request_key VARCHAR(80) NOT NULL,
  occurred_at DATETIME NOT NULL,
  PRIMARY KEY (id),
  UNIQUE KEY uq_ssh_request (request_key),
  KEY idx_ssh_shipment_order (shipment_id, order_id),
  KEY idx_ssh_shipment_time (shipment_id, occurred_at, id),
  KEY idx_ssh_order_time (order_id, occurred_at),
  KEY idx_ssh_actor_time (actor_user_id, occurred_at),
  CONSTRAINT chk_ssh_state_change CHECK (from_status IS NULL OR from_status <> to_status),
  CONSTRAINT fk_ssh_shipment_order FOREIGN KEY (shipment_id, order_id)
    REFERENCES order_shipments (id, order_id) ON DELETE RESTRICT ON UPDATE RESTRICT,
  CONSTRAINT fk_ssh_actor FOREIGN KEY (actor_user_id)
    REFERENCES users (id) ON DELETE SET NULL ON UPDATE RESTRICT
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

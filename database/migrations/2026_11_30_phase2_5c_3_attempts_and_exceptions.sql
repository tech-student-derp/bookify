-- Bookify Phase 2.5C.3: delivery attempts and shipment exception history.
-- Requires Phase 2.5C.2 and Phase 2.5B order_shipments.
-- MariaDB 10.4.32 / InnoDB. Apply after 2026_11_30_phase2_5c_2_assignments_and_status_history.sql.

CREATE TABLE IF NOT EXISTS shipment_delivery_attempts (
  id BIGINT UNSIGNED NOT NULL AUTO_INCREMENT,
  shipment_id BIGINT UNSIGNED NOT NULL,
  assignment_id BIGINT UNSIGNED NULL,
  attempt_type ENUM('pickup','delivery') NOT NULL,
  attempt_number SMALLINT UNSIGNED NOT NULL,
  request_key VARCHAR(80) NOT NULL,
  outcome ENUM('succeeded','recipient_unavailable','address_issue','recipient_refused','pickup_unavailable','parcel_issue','other') NOT NULL,
  reason VARCHAR(1000) NULL,
  attempted_at DATETIME NOT NULL,
  next_attempt_at DATETIME NULL,
  recorded_by INT UNSIGNED NOT NULL,
  created_at DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP,
  PRIMARY KEY (id),
  UNIQUE KEY uq_sda_request (request_key),
  UNIQUE KEY uq_sda_shipment_type_number (shipment_id, attempt_type, attempt_number),
  UNIQUE KEY uq_sda_id_shipment (id, shipment_id),
  KEY idx_sda_shipment_time (shipment_id, attempted_at),
  KEY idx_sda_assignment_time (assignment_id, attempted_at),
  KEY idx_sda_assignment_driver (assignment_id, shipment_id, recorded_by),
  KEY idx_sda_recorded_by (recorded_by),
  CONSTRAINT chk_sda_attempt_number CHECK (attempt_number > 0),
  CONSTRAINT chk_sda_unassigned_pickup CHECK (
    assignment_id IS NOT NULL OR (attempt_type = 'pickup' AND outcome <> 'succeeded')
  ),
  CONSTRAINT fk_sda_shipment FOREIGN KEY (shipment_id)
    REFERENCES order_shipments (id) ON DELETE RESTRICT ON UPDATE RESTRICT,
  CONSTRAINT fk_sda_assignment_driver FOREIGN KEY (assignment_id, shipment_id, recorded_by)
    REFERENCES shipment_assignments (id, shipment_id, driver_user_id)
    ON DELETE RESTRICT ON UPDATE RESTRICT,
  CONSTRAINT fk_sda_recorded_by FOREIGN KEY (recorded_by)
    REFERENCES users (id) ON DELETE RESTRICT ON UPDATE RESTRICT
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

CREATE TABLE IF NOT EXISTS shipment_exceptions (
  id BIGINT UNSIGNED NOT NULL AUTO_INCREMENT,
  shipment_id BIGINT UNSIGNED NOT NULL,
  attempt_id BIGINT UNSIGNED NULL,
  related_seller_user_id INT UNSIGNED NULL,
  exception_type ENUM('seller_preparation','seller_account_deactivated','pickup','transport','recipient_unavailable','address','damage','driver_unavailable','other') NOT NULL,
  severity ENUM('low','normal','high','critical') NOT NULL DEFAULT 'normal',
  status ENUM('open','retry_scheduled','return_authorized','resolved') NOT NULL DEFAULT 'open',
  description VARCHAR(1000) NOT NULL,
  responsible_user_id INT UNSIGNED NULL,
  opened_by INT UNSIGNED NOT NULL,
  opened_at DATETIME NOT NULL,
  resolution VARCHAR(1000) NULL,
  resolved_by INT UNSIGNED NULL,
  resolved_at DATETIME NULL,
  created_at DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP,
  updated_at DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP ON UPDATE CURRENT_TIMESTAMP,
  PRIMARY KEY (id),
  UNIQUE KEY uq_se_id_shipment (id, shipment_id),
  KEY idx_se_attempt_shipment (attempt_id, shipment_id),
  KEY idx_se_related_seller (shipment_id, related_seller_user_id),
  KEY idx_se_responsible_queue (responsible_user_id, status, opened_at),
  KEY idx_se_shipment_queue (shipment_id, status, opened_at),
  KEY idx_se_status_queue (status, opened_at),
  KEY idx_se_opened_by (opened_by),
  KEY idx_se_resolved_by (resolved_by),
  CONSTRAINT chk_se_deactivation_seller CHECK (
    exception_type <> 'seller_account_deactivated' OR related_seller_user_id IS NOT NULL
  ),
  CONSTRAINT chk_se_resolved_fields CHECK (
    (status = 'resolved' AND resolved_at IS NOT NULL AND resolution IS NOT NULL)
    OR (status <> 'resolved' AND resolved_by IS NULL AND resolved_at IS NULL AND resolution IS NULL)
  ),
  CONSTRAINT fk_se_shipment FOREIGN KEY (shipment_id)
    REFERENCES order_shipments (id) ON DELETE RESTRICT ON UPDATE RESTRICT,
  CONSTRAINT fk_se_attempt_shipment FOREIGN KEY (attempt_id, shipment_id)
    REFERENCES shipment_delivery_attempts (id, shipment_id) ON DELETE RESTRICT ON UPDATE RESTRICT,
  CONSTRAINT fk_se_related_seller_shipment FOREIGN KEY (shipment_id, related_seller_user_id)
    REFERENCES order_shipments (id, owner_user_id) ON DELETE RESTRICT ON UPDATE RESTRICT,
  CONSTRAINT fk_se_responsible FOREIGN KEY (responsible_user_id)
    REFERENCES users (id) ON DELETE RESTRICT ON UPDATE RESTRICT,
  CONSTRAINT fk_se_opened_by FOREIGN KEY (opened_by)
    REFERENCES users (id) ON DELETE RESTRICT ON UPDATE RESTRICT,
  CONSTRAINT fk_se_resolved_by FOREIGN KEY (resolved_by)
    REFERENCES users (id) ON DELETE SET NULL ON UPDATE RESTRICT
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

CREATE TABLE IF NOT EXISTS shipment_exception_history (
  id BIGINT UNSIGNED NOT NULL AUTO_INCREMENT,
  exception_id BIGINT UNSIGNED NOT NULL,
  event_type ENUM('opened','status_changed','responsibility_changed','details_changed','resolved') NOT NULL,
  from_status ENUM('open','retry_scheduled','return_authorized','resolved') NULL,
  to_status ENUM('open','retry_scheduled','return_authorized','resolved') NOT NULL,
  exception_type ENUM('seller_preparation','seller_account_deactivated','pickup','transport','recipient_unavailable','address','damage','driver_unavailable','other') NOT NULL,
  severity ENUM('low','normal','high','critical') NOT NULL,
  description VARCHAR(1000) NOT NULL,
  resolution VARCHAR(1000) NULL,
  from_responsible_user_id INT UNSIGNED NULL,
  to_responsible_user_id INT UNSIGNED NULL,
  actor_user_id INT UNSIGNED NULL,
  actor_role_snapshot VARCHAR(32) NOT NULL,
  actor_name_snapshot VARCHAR(201) NULL,
  reason VARCHAR(1000) NOT NULL,
  request_key VARCHAR(80) NOT NULL,
  occurred_at DATETIME NOT NULL,
  PRIMARY KEY (id),
  UNIQUE KEY uq_seh_request (request_key),
  KEY idx_seh_exception_time (exception_id, occurred_at, id),
  KEY idx_seh_actor_time (actor_user_id, occurred_at),
  KEY idx_seh_from_responsible (from_responsible_user_id, occurred_at),
  KEY idx_seh_to_responsible (to_responsible_user_id, occurred_at),
  CONSTRAINT chk_seh_event_status CHECK (
    (event_type = 'opened' AND from_status IS NULL AND to_status = 'open')
    OR (event_type = 'status_changed' AND from_status IS NOT NULL
      AND from_status <> to_status AND to_status <> 'resolved')
    OR (event_type IN ('responsibility_changed','details_changed')
      AND from_status IS NOT NULL AND from_status = to_status)
    OR (event_type = 'resolved' AND from_status IS NOT NULL AND from_status <> 'resolved'
      AND to_status = 'resolved')
  ),
  CONSTRAINT chk_seh_system_actor CHECK (
    actor_user_id IS NOT NULL OR actor_role_snapshot = 'system'
  ),
  CONSTRAINT fk_seh_exception FOREIGN KEY (exception_id)
    REFERENCES shipment_exceptions (id) ON DELETE RESTRICT ON UPDATE RESTRICT,
  CONSTRAINT fk_seh_from_responsible FOREIGN KEY (from_responsible_user_id)
    REFERENCES users (id) ON DELETE RESTRICT ON UPDATE RESTRICT,
  CONSTRAINT fk_seh_to_responsible FOREIGN KEY (to_responsible_user_id)
    REFERENCES users (id) ON DELETE RESTRICT ON UPDATE RESTRICT,
  CONSTRAINT fk_seh_actor FOREIGN KEY (actor_user_id)
    REFERENCES users (id) ON DELETE SET NULL ON UPDATE RESTRICT
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

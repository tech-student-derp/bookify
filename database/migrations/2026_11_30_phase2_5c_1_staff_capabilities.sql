-- Bookify Phase 2.5C.1: explicit delivery staff capability grants.
-- Requires users from database/bookify.sql and Phase 2 account_status.
-- MariaDB 10.4.32 / InnoDB. Apply after Phase 2.5B; draft only.

CREATE TABLE IF NOT EXISTS delivery_staff_capabilities (
  user_id INT UNSIGNED NOT NULL,
  capability ENUM('delivery_driver','cash_handler','delivery_dispatcher') NOT NULL,
  status ENUM('active','inactive') NOT NULL DEFAULT 'active',
  granted_by INT UNSIGNED NOT NULL,
  granted_at DATETIME NOT NULL,
  grant_reason VARCHAR(1000) NOT NULL,
  revoked_by INT UNSIGNED NULL,
  revoked_at DATETIME NULL,
  revoke_reason VARCHAR(1000) NULL,
  created_at DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP,
  updated_at DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP ON UPDATE CURRENT_TIMESTAMP,
  PRIMARY KEY (user_id, capability),
  KEY idx_dsc_cap_status_user (capability, status, user_id),
  KEY idx_dsc_granted_by (granted_by, granted_at),
  KEY idx_dsc_revoked_by (revoked_by, revoked_at),
  CONSTRAINT chk_dsc_revocation_fields CHECK (
    (status = 'active' AND revoked_by IS NULL AND revoked_at IS NULL AND revoke_reason IS NULL)
    OR (status = 'inactive' AND revoked_by IS NOT NULL AND revoked_at IS NOT NULL
      AND revoke_reason IS NOT NULL)
  ),
  CONSTRAINT fk_dsc_user FOREIGN KEY (user_id)
    REFERENCES users (id) ON DELETE RESTRICT ON UPDATE RESTRICT,
  CONSTRAINT fk_dsc_granted_by FOREIGN KEY (granted_by)
    REFERENCES users (id) ON DELETE RESTRICT ON UPDATE RESTRICT,
  CONSTRAINT fk_dsc_revoked_by FOREIGN KEY (revoked_by)
    REFERENCES users (id) ON DELETE RESTRICT ON UPDATE RESTRICT
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

CREATE TABLE IF NOT EXISTS delivery_staff_capability_events (
  id BIGINT UNSIGNED NOT NULL AUTO_INCREMENT,
  user_id INT UNSIGNED NOT NULL,
  capability ENUM('delivery_driver','cash_handler','delivery_dispatcher') NOT NULL,
  event_type ENUM('granted','revoked','reactivated') NOT NULL,
  previous_status ENUM('active','inactive') NULL,
  new_status ENUM('active','inactive') NOT NULL,
  admin_user_id INT UNSIGNED NOT NULL,
  reason VARCHAR(1000) NOT NULL,
  request_key VARCHAR(80) NOT NULL,
  occurred_at DATETIME NOT NULL,
  PRIMARY KEY (id),
  UNIQUE KEY uq_dsce_request (request_key),
  KEY idx_dsce_capability (user_id, capability),
  KEY idx_dsce_admin_time (admin_user_id, occurred_at),
  CONSTRAINT chk_dsce_transition CHECK (
    (event_type = 'granted' AND previous_status IS NULL AND new_status = 'active')
    OR (event_type = 'revoked' AND previous_status IS NOT NULL
      AND previous_status = 'active' AND new_status = 'inactive')
    OR (event_type = 'reactivated' AND previous_status IS NOT NULL
      AND previous_status = 'inactive' AND new_status = 'active')
  ),
  CONSTRAINT fk_dsce_capability FOREIGN KEY (user_id, capability)
    REFERENCES delivery_staff_capabilities (user_id, capability)
    ON DELETE RESTRICT ON UPDATE RESTRICT,
  CONSTRAINT fk_dsce_admin FOREIGN KEY (admin_user_id)
    REFERENCES users (id) ON DELETE RESTRICT ON UPDATE RESTRICT
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

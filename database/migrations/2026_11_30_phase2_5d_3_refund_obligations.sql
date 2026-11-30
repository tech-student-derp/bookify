-- Bookify Phase 2.5D.3: shipment-scoped refund obligations and immutable issue ledger.
-- Requires 2.5D.1/.2, Phase 2.5B, Phase 2.5C, and Phase 3 refund_requests.
-- Legacy refund rows remain NULL-valued; this migration does not invent history.

ALTER TABLE refund_requests
  ADD COLUMN requested_amount DECIMAL(10,2) NULL,
  ADD COLUMN currency CHAR(3) CHARACTER SET ascii NULL,
  ADD UNIQUE KEY uq_refund_requests_id_order_customer (id, order_id, customer_id),
  ADD CONSTRAINT chk_refund_requests_amount_positive CHECK (requested_amount IS NULL OR requested_amount > 0),
  ADD CONSTRAINT chk_refund_requests_amount_currency_pair CHECK (
    (requested_amount IS NULL AND currency IS NULL) OR (requested_amount IS NOT NULL AND currency IS NOT NULL)
  );

CREATE TABLE IF NOT EXISTS shipment_cod_refund_requests (
  id BIGINT UNSIGNED NOT NULL AUTO_INCREMENT,
  shipment_id BIGINT UNSIGNED NOT NULL,
  order_id BIGINT UNSIGNED NOT NULL,
  source_adjustment_id BIGINT UNSIGNED NOT NULL,
  source_refund_request_id BIGINT UNSIGNED NOT NULL,
  amount_requested DECIMAL(10,2) NOT NULL,
  amount_approved DECIMAL(10,2) NULL,
  currency CHAR(3) CHARACTER SET ascii NOT NULL,
  status ENUM('pending_approval','approved_pending_issue','partially_issued','issued','rejected','cancelled') NOT NULL DEFAULT 'pending_approval',
  reason VARCHAR(1000) NOT NULL,
  requested_by INT UNSIGNED NOT NULL,
  approved_by INT UNSIGNED NULL,
  requested_by_name_snapshot VARCHAR(201) NOT NULL,
  approved_by_name_snapshot VARCHAR(201) NULL,
  requested_at DATETIME NOT NULL,
  approved_at DATETIME NULL,
  request_key VARCHAR(80) NOT NULL,
  created_at DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP,
  updated_at DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP ON UPDATE CURRENT_TIMESTAMP,
  PRIMARY KEY (id),
  UNIQUE KEY uq_scrr_request_key (request_key),
  UNIQUE KEY uq_scrr_id_shipment_order (id, shipment_id, order_id),
  UNIQUE KEY uq_scrr_adjustment_shipment (source_adjustment_id, shipment_id),
  UNIQUE KEY uq_scrr_source_request_shipment (source_refund_request_id, shipment_id),
  KEY idx_scrr_shipment_order (shipment_id, order_id),
  KEY idx_scrr_shipment_status_time (shipment_id, status, requested_at),
  KEY idx_scrr_adjustment_shipment (source_adjustment_id, shipment_id),
  KEY idx_scrr_source_customer_request (source_refund_request_id, order_id, requested_by),
  KEY idx_scrr_requested_by_time (requested_by, requested_at),
  KEY idx_scrr_approved_by_time (approved_by, approved_at),
  KEY idx_scrr_currency (currency),
  CONSTRAINT chk_scrr_amounts CHECK (amount_requested > 0 AND (amount_approved IS NULL OR (amount_approved > 0 AND amount_approved <= amount_requested))),
  CONSTRAINT chk_scrr_approval_pair CHECK ((approved_by IS NULL AND approved_at IS NULL AND approved_by_name_snapshot IS NULL) OR (approved_by IS NOT NULL AND approved_at IS NOT NULL AND approved_by_name_snapshot IS NOT NULL)),
  CONSTRAINT fk_scrr_shipment_order FOREIGN KEY (shipment_id, order_id)
    REFERENCES order_shipments (id, order_id) ON DELETE RESTRICT ON UPDATE RESTRICT,
  CONSTRAINT fk_scrr_shipment_currency FOREIGN KEY (shipment_id, currency)
    REFERENCES order_shipments (id, currency) ON DELETE RESTRICT ON UPDATE RESTRICT,
  CONSTRAINT fk_scrr_adjustment FOREIGN KEY (source_adjustment_id, shipment_id)
    REFERENCES shipment_cod_adjustments (id, shipment_id) ON DELETE RESTRICT ON UPDATE RESTRICT,
  CONSTRAINT fk_scrr_source_request FOREIGN KEY (source_refund_request_id, order_id, requested_by)
    REFERENCES refund_requests (id, order_id, customer_id) ON DELETE RESTRICT ON UPDATE RESTRICT,
  CONSTRAINT fk_scrr_requester FOREIGN KEY (requested_by)
    REFERENCES users (id) ON DELETE RESTRICT ON UPDATE RESTRICT,
  CONSTRAINT fk_scrr_approver FOREIGN KEY (approved_by)
    REFERENCES users (id) ON DELETE RESTRICT ON UPDATE RESTRICT
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

CREATE TABLE IF NOT EXISTS shipment_cod_refund_components (
  id BIGINT UNSIGNED NOT NULL AUTO_INCREMENT,
  refund_request_id BIGINT UNSIGNED NOT NULL,
  shipment_id BIGINT UNSIGNED NOT NULL,
  order_id BIGINT UNSIGNED NOT NULL,
  order_item_id BIGINT UNSIGNED NULL,
  component_type ENUM('book_price','delivery_fee') NOT NULL,
  component_key VARCHAR(64) NOT NULL,
  delivery_fee_slot TINYINT NULL,
  amount_requested DECIMAL(10,2) NOT NULL,
  amount_approved DECIMAL(10,2) NULL,
  currency CHAR(3) CHARACTER SET ascii NOT NULL,
  created_at DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP,
  PRIMARY KEY (id),
  UNIQUE KEY uq_scrc_request_component (refund_request_id, component_key),
  UNIQUE KEY uq_scrc_request_type_item (refund_request_id, component_type, order_item_id),
  UNIQUE KEY uq_scrc_request_fee_slot (refund_request_id, delivery_fee_slot),
  UNIQUE KEY uq_scrc_exact_component (id, refund_request_id, shipment_id, order_id, component_type, component_key, currency),
  KEY idx_scrc_request_shipment_order (refund_request_id, shipment_id, order_id),
  KEY idx_scrc_item_shipment (order_item_id, shipment_id),
  KEY idx_scrc_shipment_type_item (shipment_id, component_type, order_item_id),
  KEY idx_scrc_currency (currency),
  CONSTRAINT chk_scrc_component_amounts CHECK (
    amount_requested > 0 AND (amount_approved IS NULL OR (amount_approved > 0 AND amount_approved <= amount_requested))
  ),
  CONSTRAINT chk_scrc_component_shape CHECK (
    (component_type = 'book_price' AND order_item_id IS NOT NULL AND delivery_fee_slot IS NULL)
    OR (component_type = 'delivery_fee' AND order_item_id IS NULL AND delivery_fee_slot = 1)
  ),
  CONSTRAINT fk_scrc_refund_request FOREIGN KEY (refund_request_id, shipment_id, order_id)
    REFERENCES shipment_cod_refund_requests (id, shipment_id, order_id) ON DELETE RESTRICT ON UPDATE RESTRICT,
  CONSTRAINT fk_scrc_item FOREIGN KEY (order_item_id, shipment_id)
    REFERENCES order_items (id, shipment_id) ON DELETE RESTRICT ON UPDATE RESTRICT,
  CONSTRAINT fk_scrc_shipment_currency FOREIGN KEY (shipment_id, currency)
    REFERENCES order_shipments (id, currency) ON DELETE RESTRICT ON UPDATE RESTRICT
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

CREATE TABLE IF NOT EXISTS shipment_cod_refund_request_events (
  id BIGINT UNSIGNED NOT NULL AUTO_INCREMENT,
  refund_request_id BIGINT UNSIGNED NOT NULL,
  shipment_id BIGINT UNSIGNED NOT NULL,
  order_id BIGINT UNSIGNED NOT NULL,
  refund_component_id BIGINT UNSIGNED NULL,
  component_type ENUM('book_price','delivery_fee') NULL,
  component_key VARCHAR(64) NULL,
  currency CHAR(3) CHARACTER SET ascii NULL,
  event_type ENUM('created','approved','rejected','cancelled','partially_issued','issued') NOT NULL,
  from_status ENUM('pending_approval','approved_pending_issue','partially_issued','issued','rejected','cancelled') NULL,
  to_status ENUM('pending_approval','approved_pending_issue','partially_issued','issued','rejected','cancelled') NOT NULL,
  amount_before DECIMAL(10,2) NULL,
  amount_after DECIMAL(10,2) NULL,
  actor_user_id INT UNSIGNED NOT NULL,
  actor_role_snapshot VARCHAR(32) NOT NULL,
  actor_name_snapshot VARCHAR(201) NOT NULL,
  reason VARCHAR(1000) NOT NULL,
  request_key VARCHAR(80) NOT NULL,
  occurred_at DATETIME NOT NULL,
  PRIMARY KEY (id),
  UNIQUE KEY uq_scrre_request (request_key),
  KEY idx_scrre_request_shipment_order (refund_request_id, shipment_id, order_id),
  KEY idx_scrre_exact_component (refund_component_id, refund_request_id, shipment_id, order_id, component_type, component_key, currency),
  KEY idx_scrre_shipment_time (shipment_id, occurred_at),
  KEY idx_scrre_actor_time (actor_user_id, occurred_at),
  CONSTRAINT chk_scrre_component_tuple CHECK (
    (refund_component_id IS NULL AND component_type IS NULL AND component_key IS NULL AND currency IS NULL)
    OR (refund_component_id IS NOT NULL AND component_type IS NOT NULL AND component_key IS NOT NULL AND currency IS NOT NULL)
  ),
  CONSTRAINT fk_scrre_refund_request FOREIGN KEY (refund_request_id, shipment_id, order_id)
    REFERENCES shipment_cod_refund_requests (id, shipment_id, order_id) ON DELETE RESTRICT ON UPDATE RESTRICT,
  CONSTRAINT fk_scrre_component FOREIGN KEY (refund_component_id, refund_request_id, shipment_id, order_id, component_type, component_key, currency)
    REFERENCES shipment_cod_refund_components (id, refund_request_id, shipment_id, order_id, component_type, component_key, currency) ON DELETE RESTRICT ON UPDATE RESTRICT,
  CONSTRAINT fk_scrre_actor FOREIGN KEY (actor_user_id)
    REFERENCES users (id) ON DELETE RESTRICT ON UPDATE RESTRICT
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

CREATE TABLE IF NOT EXISTS shipment_cod_refund_events (
  id BIGINT UNSIGNED NOT NULL AUTO_INCREMENT,
  refund_request_id BIGINT UNSIGNED NOT NULL,
  refund_component_id BIGINT UNSIGNED NOT NULL,
  shipment_id BIGINT UNSIGNED NOT NULL,
  order_id BIGINT UNSIGNED NOT NULL,
  component_type ENUM('book_price','delivery_fee') NOT NULL,
  component_key VARCHAR(64) NOT NULL,
  amount_refunded DECIMAL(10,2) NOT NULL,
  currency CHAR(3) CHARACTER SET ascii NOT NULL,
  refund_method VARCHAR(32) NOT NULL,
  reference_code VARCHAR(120) NULL,
  issued_by INT UNSIGNED NOT NULL,
  issued_by_name_snapshot VARCHAR(201) NOT NULL,
  issued_by_role_snapshot VARCHAR(32) NOT NULL,
  idempotency_key VARCHAR(80) NOT NULL,
  refunded_at DATETIME NOT NULL,
  created_at DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP,
  PRIMARY KEY (id),
  UNIQUE KEY uq_scre_idempotency (idempotency_key),
  KEY idx_scre_request_shipment_order (refund_request_id, shipment_id, order_id),
  KEY idx_scre_exact_component (refund_component_id, refund_request_id, shipment_id, order_id, component_type, component_key, currency),
  KEY idx_scre_shipment_refunded (shipment_id, refunded_at),
  KEY idx_scre_issuer_refunded (issued_by, refunded_at),
  CONSTRAINT chk_scre_amount CHECK (amount_refunded > 0),
  CONSTRAINT fk_scre_refund_request FOREIGN KEY (refund_request_id, shipment_id, order_id)
    REFERENCES shipment_cod_refund_requests (id, shipment_id, order_id) ON DELETE RESTRICT ON UPDATE RESTRICT,
  CONSTRAINT fk_scre_component FOREIGN KEY (refund_component_id, refund_request_id, shipment_id, order_id, component_type, component_key, currency)
    REFERENCES shipment_cod_refund_components (id, refund_request_id, shipment_id, order_id, component_type, component_key, currency) ON DELETE RESTRICT ON UPDATE RESTRICT,
  CONSTRAINT fk_scre_issuer FOREIGN KEY (issued_by)
    REFERENCES users (id) ON DELETE RESTRICT ON UPDATE RESTRICT
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

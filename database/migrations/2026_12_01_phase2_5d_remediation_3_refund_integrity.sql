-- Bookify Phase 2.5D Remediation Batch 3: refund integrity.
-- Apply once after Phase 2.5D.1-.4, Batch 1, and Batch 2.
-- MariaDB 10.4.32 / InnoDB. One-time additive migration; preserves historical records.

-- Bind new book_price refund components to physical order items without
-- fabricating metadata on any pre-existing rows.
ALTER TABLE shipment_cod_refund_components
  ADD COLUMN item_format_snapshot ENUM('Physical','E-book') NULL AFTER order_item_id,
  ADD KEY idx_scrc_item_format (order_item_id, shipment_id, item_format_snapshot),
  ADD CONSTRAINT chk_scrc_format_snapshot CHECK (
    item_format_snapshot IS NULL OR (component_type = 'book_price' AND item_format_snapshot = 'Physical')
  ),
  ADD CONSTRAINT fk_scrc_physical_item FOREIGN KEY (order_item_id, shipment_id, item_format_snapshot)
    REFERENCES order_items (id, shipment_id, format_snapshot) ON DELETE RESTRICT ON UPDATE RESTRICT;

-- Derived lock-summary and event-state tables avoid Error 1442 (triggers
-- querying their own target table) and provide current-read FOR UPDATE locks
-- under REPEATABLE READ.
CREATE TABLE shipment_cod_refund_customer_request_totals (
  source_refund_request_id BIGINT UNSIGNED NOT NULL,
  requested_amount_total DECIMAL(12,2) NOT NULL DEFAULT 0.00,
  approved_amount_total DECIMAL(12,2) NOT NULL DEFAULT 0.00,
  updated_at DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP ON UPDATE CURRENT_TIMESTAMP,
  PRIMARY KEY (source_refund_request_id),
  CONSTRAINT chk_scrcrt_amounts CHECK (requested_amount_total >= 0 AND approved_amount_total >= 0),
  CONSTRAINT fk_scrcrt_request FOREIGN KEY (source_refund_request_id)
    REFERENCES refund_requests (id) ON DELETE RESTRICT ON UPDATE RESTRICT
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

CREATE TABLE shipment_cod_refund_component_totals (
  shipment_id BIGINT UNSIGNED NOT NULL,
  component_key VARCHAR(64) NOT NULL,
  component_type ENUM('book_price','delivery_fee') NOT NULL,
  order_item_id BIGINT UNSIGNED NULL,
  approved_amount DECIMAL(12,2) NOT NULL DEFAULT 0.00,
  issued_amount DECIMAL(12,2) NOT NULL DEFAULT 0.00,
  updated_at DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP ON UPDATE CURRENT_TIMESTAMP,
  PRIMARY KEY (shipment_id, component_key),
  KEY idx_scrct_item (order_item_id, shipment_id),
  KEY idx_scrct_type (shipment_id, component_type),
  CONSTRAINT chk_scrct_amounts CHECK (approved_amount >= 0 AND issued_amount >= 0 AND issued_amount <= approved_amount),
  CONSTRAINT chk_scrct_component CHECK (
    (component_type = 'book_price' AND order_item_id IS NOT NULL AND component_key = CONCAT('item:', order_item_id))
    OR (component_type = 'delivery_fee' AND order_item_id IS NULL AND component_key = 'shipment_delivery_fee')
  ),
  CONSTRAINT fk_scrct_shipment FOREIGN KEY (shipment_id)
    REFERENCES order_shipments (id) ON DELETE RESTRICT ON UPDATE RESTRICT,
  CONSTRAINT fk_scrct_item FOREIGN KEY (order_item_id, shipment_id)
    REFERENCES order_items (id, shipment_id) ON DELETE RESTRICT ON UPDATE RESTRICT
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

CREATE TABLE shipment_cod_refund_request_totals (
  refund_request_id BIGINT UNSIGNED NOT NULL,
  component_requested_total DECIMAL(12,2) NOT NULL DEFAULT 0.00,
  component_approved_total DECIMAL(12,2) NOT NULL DEFAULT 0.00,
  issued_total DECIMAL(12,2) NOT NULL DEFAULT 0.00,
  created_event_id BIGINT UNSIGNED NULL,
  approved_event_id BIGINT UNSIGNED NULL,
  rejected_event_id BIGINT UNSIGNED NULL,
  cancelled_event_id BIGINT UNSIGNED NULL,
  last_issue_event_id BIGINT UNSIGNED NULL,
  issued_event_id BIGINT UNSIGNED NULL,
  updated_at DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP ON UPDATE CURRENT_TIMESTAMP,
  PRIMARY KEY (refund_request_id),
  UNIQUE KEY uq_scrrt_created (created_event_id),
  UNIQUE KEY uq_scrrt_approved (approved_event_id),
  UNIQUE KEY uq_scrrt_rejected (rejected_event_id),
  UNIQUE KEY uq_scrrt_cancelled (cancelled_event_id),
  UNIQUE KEY uq_scrrt_issued (issued_event_id),
  CONSTRAINT chk_scrrt_amounts CHECK (
    component_requested_total >= 0 AND component_approved_total >= 0 AND issued_total >= 0
  ),
  CONSTRAINT fk_scrrt_request FOREIGN KEY (refund_request_id)
    REFERENCES shipment_cod_refund_requests (id) ON DELETE RESTRICT ON UPDATE RESTRICT
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

CREATE TABLE shipment_cod_refund_component_issue_totals (
  refund_component_id BIGINT UNSIGNED NOT NULL,
  issued_amount DECIMAL(12,2) NOT NULL DEFAULT 0.00,
  updated_at DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP ON UPDATE CURRENT_TIMESTAMP,
  PRIMARY KEY (refund_component_id),
  CONSTRAINT chk_scrcit_amount CHECK (issued_amount >= 0),
  CONSTRAINT fk_scrcit_component FOREIGN KEY (refund_component_id)
    REFERENCES shipment_cod_refund_components (id) ON DELETE RESTRICT ON UPDATE RESTRICT
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

-- One-time initialization of derived totals from existing immutable/approved records.
INSERT INTO shipment_cod_refund_customer_request_totals (
  source_refund_request_id, requested_amount_total, approved_amount_total
)
SELECT
  r.id,
  COALESCE(SUM(CASE WHEN sr.status NOT IN ('rejected','cancelled') THEN sr.amount_requested ELSE 0.00 END), 0.00),
  COALESCE(SUM(CASE WHEN sr.status IN ('approved_pending_issue','partially_issued','issued') THEN COALESCE(sr.amount_approved, 0.00) ELSE 0.00 END), 0.00)
FROM refund_requests r
LEFT JOIN shipment_cod_refund_requests sr ON sr.source_refund_request_id = r.id
GROUP BY r.id;

INSERT INTO shipment_cod_refund_component_totals (
  shipment_id, component_key, component_type, order_item_id, approved_amount, issued_amount
)
SELECT
  c.shipment_id,
  CASE WHEN c.component_type = 'book_price' THEN CONCAT('item:', c.order_item_id) ELSE 'shipment_delivery_fee' END,
  c.component_type,
  CASE WHEN c.component_type = 'book_price' THEN c.order_item_id ELSE NULL END,
  COALESCE(SUM(CASE WHEN r.status IN ('approved_pending_issue','partially_issued','issued') THEN COALESCE(c.amount_approved, 0.00) ELSE 0.00 END), 0.00),
  COALESCE(SUM(COALESCE(ie.issued_sum, 0.00)), 0.00)
FROM shipment_cod_refund_components c
JOIN shipment_cod_refund_requests r ON r.id = c.refund_request_id
LEFT JOIN (
  SELECT refund_component_id, SUM(amount_refunded) AS issued_sum
  FROM shipment_cod_refund_events
  GROUP BY refund_component_id
) ie ON ie.refund_component_id = c.id
GROUP BY
  c.shipment_id,
  CASE WHEN c.component_type = 'book_price' THEN CONCAT('item:', c.order_item_id) ELSE 'shipment_delivery_fee' END,
  c.component_type,
  CASE WHEN c.component_type = 'book_price' THEN c.order_item_id ELSE NULL END;

INSERT INTO shipment_cod_refund_request_totals (
  refund_request_id, component_requested_total, component_approved_total, issued_total,
  created_event_id, approved_event_id, rejected_event_id, cancelled_event_id,
  last_issue_event_id, issued_event_id
)
SELECT
  r.id,
  COALESCE(comp.req_sum, 0.00),
  COALESCE(comp.app_sum, 0.00),
  COALESCE(iss.iss_sum, 0.00),
  ev.created_id,
  ev.approved_id,
  ev.rejected_id,
  ev.cancelled_id,
  ev.last_issue_id,
  ev.issued_id
FROM shipment_cod_refund_requests r
LEFT JOIN (
  SELECT refund_request_id, SUM(amount_requested) AS req_sum, SUM(COALESCE(amount_approved, 0.00)) AS app_sum
  FROM shipment_cod_refund_components
  GROUP BY refund_request_id
) comp ON comp.refund_request_id = r.id
LEFT JOIN (
  SELECT refund_request_id, SUM(amount_refunded) AS iss_sum
  FROM shipment_cod_refund_events
  GROUP BY refund_request_id
) iss ON iss.refund_request_id = r.id
LEFT JOIN (
  SELECT
    refund_request_id,
    MIN(CASE WHEN refund_component_id IS NULL AND event_type = 'created' THEN id END) AS created_id,
    MIN(CASE WHEN refund_component_id IS NULL AND event_type = 'approved' THEN id END) AS approved_id,
    MIN(CASE WHEN refund_component_id IS NULL AND event_type = 'rejected' THEN id END) AS rejected_id,
    MIN(CASE WHEN refund_component_id IS NULL AND event_type = 'cancelled' THEN id END) AS cancelled_id,
    MAX(CASE WHEN refund_component_id IS NULL AND event_type IN ('partially_issued','issued') THEN id END) AS last_issue_id,
    MIN(CASE WHEN refund_component_id IS NULL AND event_type = 'issued' THEN id END) AS issued_id
  FROM shipment_cod_refund_request_events
  GROUP BY refund_request_id
) ev ON ev.refund_request_id = r.id;

INSERT INTO shipment_cod_refund_component_issue_totals (refund_component_id, issued_amount)
SELECT c.id, COALESCE(SUM(e.amount_refunded), 0.00)
FROM shipment_cod_refund_components c
LEFT JOIN shipment_cod_refund_events e ON e.refund_component_id = c.id
GROUP BY c.id;

DELIMITER //

-- Replace D.4 refund request insert guard with cross-shipment customer-request
-- cap, currency match, and source adjustment checks.
DROP TRIGGER IF EXISTS trg_scrr_approval_guard_before_insert//
CREATE TRIGGER trg_scrr_approval_guard_before_insert
BEFORE INSERT ON shipment_cod_refund_requests
FOR EACH ROW
BEGIN
  DECLARE v_customer_status VARCHAR(32) DEFAULT NULL;
  DECLARE v_customer_amount DECIMAL(10,2) DEFAULT NULL;
  DECLARE v_customer_currency CHAR(3) CHARACTER SET ascii DEFAULT NULL;
  DECLARE v_cust_req_total DECIMAL(12,2) DEFAULT 0.00;
  DECLARE v_adj_type VARCHAR(32) DEFAULT NULL;
  DECLARE v_adj_status VARCHAR(32) DEFAULT NULL;
  DECLARE v_adj_amount DECIMAL(10,2) DEFAULT NULL;

  IF NEW.status <> 'pending_approval' OR NEW.amount_approved IS NOT NULL
    OR NEW.approved_by IS NOT NULL OR NEW.approved_at IS NOT NULL
    OR NEW.approved_by_name_snapshot IS NOT NULL THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'New refund obligations must begin pending approval';
  END IF;

  SELECT status, requested_amount, currency
    INTO v_customer_status, v_customer_amount, v_customer_currency
    FROM refund_requests
    WHERE id = NEW.source_refund_request_id AND order_id = NEW.order_id AND customer_id = NEW.requested_by
    FOR UPDATE;
  IF v_customer_status IS NULL OR v_customer_status = 'rejected'
    OR v_customer_amount IS NULL OR v_customer_currency IS NULL THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Customer refund request is missing, rejected, or lacks amount/currency';
  END IF;
  IF NEW.currency <> v_customer_currency THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Refund obligation currency does not match customer refund request';
  END IF;

  INSERT IGNORE INTO shipment_cod_refund_customer_request_totals
    (source_refund_request_id, requested_amount_total, approved_amount_total)
    VALUES (NEW.source_refund_request_id, 0.00, 0.00);
  SELECT requested_amount_total INTO v_cust_req_total
    FROM shipment_cod_refund_customer_request_totals
    WHERE source_refund_request_id = NEW.source_refund_request_id FOR UPDATE;
  IF NEW.amount_requested > v_customer_amount OR v_cust_req_total + NEW.amount_requested > v_customer_amount THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Refund obligations exceed customer refund request amount';
  END IF;

  SELECT adjustment_type, status, amount
    INTO v_adj_type, v_adj_status, v_adj_amount
    FROM shipment_cod_adjustments
    WHERE id = NEW.source_adjustment_id AND shipment_id = NEW.shipment_id
    FOR UPDATE;
  IF v_adj_type IS NULL OR v_adj_type <> 'reduce_due' OR v_adj_status = 'rejected'
    OR NEW.amount_requested > v_adj_amount THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Refund obligation requires a non-rejected reduce_due adjustment covering the requested amount';
  END IF;
END//

CREATE TRIGGER trg_scrr_totals_after_insert
AFTER INSERT ON shipment_cod_refund_requests
FOR EACH ROW
BEGIN
  INSERT IGNORE INTO shipment_cod_refund_customer_request_totals
    (source_refund_request_id, requested_amount_total, approved_amount_total)
    VALUES (NEW.source_refund_request_id, 0.00, 0.00);
  UPDATE shipment_cod_refund_customer_request_totals
    SET requested_amount_total = requested_amount_total + NEW.amount_requested
    WHERE source_refund_request_id = NEW.source_refund_request_id;
  INSERT IGNORE INTO shipment_cod_refund_request_totals (refund_request_id) VALUES (NEW.id);
END//

-- Replace D.4 component insert guard: require pending parent, canonical key,
-- physical item format, and component sum within parent amount_requested.
DROP TRIGGER IF EXISTS trg_scrc_paid_cap_before_insert//
CREATE TRIGGER trg_scrc_paid_cap_before_insert
BEFORE INSERT ON shipment_cod_refund_components
FOR EACH ROW
BEGIN
  DECLARE v_req_shipment BIGINT UNSIGNED DEFAULT NULL;
  DECLARE v_req_order BIGINT UNSIGNED DEFAULT NULL;
  DECLARE v_req_status VARCHAR(32) DEFAULT NULL;
  DECLARE v_req_amount DECIMAL(10,2) DEFAULT NULL;
  DECLARE v_req_currency CHAR(3) CHARACTER SET ascii DEFAULT NULL;
  DECLARE v_item_format VARCHAR(16) DEFAULT NULL;
  DECLARE v_comp_req_total DECIMAL(12,2) DEFAULT 0.00;

  IF NEW.amount_approved IS NOT NULL THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Create refund components unapproved; approve in a locked obligation transaction';
  END IF;

  SELECT shipment_id, order_id, status, amount_requested, currency
    INTO v_req_shipment, v_req_order, v_req_status, v_req_amount, v_req_currency
    FROM shipment_cod_refund_requests WHERE id = NEW.refund_request_id FOR UPDATE;
  IF v_req_status IS NULL OR v_req_status <> 'pending_approval' THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Refund components can only be added while the obligation is pending approval';
  END IF;
  IF NEW.shipment_id <> v_req_shipment OR NEW.order_id <> v_req_order OR NEW.currency <> v_req_currency THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Refund component does not match parent obligation shipment, order, or currency';
  END IF;

  IF NEW.component_type = 'book_price' THEN
    IF NEW.order_item_id IS NULL OR NEW.item_format_snapshot IS NULL OR NEW.item_format_snapshot <> 'Physical'
      OR NEW.delivery_fee_slot IS NOT NULL OR NEW.component_key <> CONCAT('item:', NEW.order_item_id) THEN
      SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Book-price refund component must use canonical key item:<id> and Physical format';
    END IF;
    SELECT format_snapshot INTO v_item_format
      FROM order_items WHERE id = NEW.order_item_id AND shipment_id = NEW.shipment_id FOR UPDATE;
    IF v_item_format IS NULL OR v_item_format <> 'Physical' THEN
      SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Book-price refund component must reference a physical item in this shipment';
    END IF;
  ELSEIF NEW.component_type = 'delivery_fee' THEN
    IF NEW.order_item_id IS NOT NULL OR NEW.item_format_snapshot IS NOT NULL
      OR NEW.delivery_fee_slot <> 1 OR NEW.component_key <> 'shipment_delivery_fee' THEN
      SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Delivery-fee refund component must use canonical key shipment_delivery_fee';
    END IF;
  ELSE
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Unknown refund component type';
  END IF;

  INSERT IGNORE INTO shipment_cod_refund_request_totals (refund_request_id) VALUES (NEW.refund_request_id);
  SELECT component_requested_total INTO v_comp_req_total
    FROM shipment_cod_refund_request_totals WHERE refund_request_id = NEW.refund_request_id FOR UPDATE;
  IF v_comp_req_total + NEW.amount_requested > v_req_amount THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Refund components exceed obligation requested amount';
  END IF;
END//

CREATE TRIGGER trg_scrc_totals_after_insert
AFTER INSERT ON shipment_cod_refund_components
FOR EACH ROW
BEGIN
  INSERT IGNORE INTO shipment_cod_refund_request_totals (refund_request_id) VALUES (NEW.refund_request_id);
  UPDATE shipment_cod_refund_request_totals
    SET component_requested_total = component_requested_total + NEW.amount_requested
    WHERE refund_request_id = NEW.refund_request_id;
  INSERT IGNORE INTO shipment_cod_refund_component_issue_totals (refund_component_id, issued_amount)
    VALUES (NEW.id, 0.00);
END//

-- Replace D.4 component update guard: freeze identity/requested fields, block
-- edits after parent leaves pending_approval, forbid clearing approval, and
-- serialize paid-basis caps via Batch 1 and Batch 3 derived total tables.
DROP TRIGGER IF EXISTS trg_scrc_paid_cap_before_update//
CREATE TRIGGER trg_scrc_paid_cap_before_update
BEFORE UPDATE ON shipment_cod_refund_components
FOR EACH ROW
BEGIN
  DECLARE v_req_status VARCHAR(32) DEFAULT NULL;
  DECLARE v_locked_shipment BIGINT UNSIGNED DEFAULT NULL;
  DECLARE v_paid DECIMAL(12,2) DEFAULT 0.00;
  DECLARE v_existing_approved DECIMAL(12,2) DEFAULT 0.00;

  IF NEW.refund_request_id <> OLD.refund_request_id OR NEW.shipment_id <> OLD.shipment_id
    OR NEW.order_id <> OLD.order_id OR NOT (NEW.order_item_id <=> OLD.order_item_id)
    OR NOT (NEW.item_format_snapshot <=> OLD.item_format_snapshot)
    OR NEW.component_type <> OLD.component_type OR NEW.component_key <> OLD.component_key
    OR NOT (NEW.delivery_fee_slot <=> OLD.delivery_fee_slot)
    OR NEW.amount_requested <> OLD.amount_requested OR NEW.currency <> OLD.currency THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Refund component identity and requested amount are immutable';
  END IF;

  SELECT status INTO v_req_status
    FROM shipment_cod_refund_requests WHERE id = NEW.refund_request_id FOR UPDATE;
  IF v_req_status <> 'pending_approval' THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Refund components cannot be modified after the obligation leaves pending approval';
  END IF;

  IF OLD.amount_approved IS NOT NULL AND NEW.amount_approved IS NULL THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Refund component approval amount cannot be cleared';
  END IF;

  IF NEW.amount_approved IS NOT NULL THEN
    SELECT shipment_id INTO v_locked_shipment FROM shipment_cod_accounts
      WHERE shipment_id = NEW.shipment_id FOR UPDATE;
    IF v_locked_shipment IS NULL THEN
      SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'COD account is missing';
    END IF;
    SELECT COALESCE(allocated_amount, 0.00) INTO v_paid
      FROM shipment_cod_component_allocation_totals
      WHERE shipment_id = NEW.shipment_id AND component_key = NEW.component_key FOR UPDATE;
    INSERT IGNORE INTO shipment_cod_refund_component_totals
      (shipment_id, component_key, component_type, order_item_id, approved_amount, issued_amount)
      VALUES (NEW.shipment_id, NEW.component_key, NEW.component_type, NEW.order_item_id, 0.00, 0.00);
    SELECT approved_amount INTO v_existing_approved
      FROM shipment_cod_refund_component_totals
      WHERE shipment_id = NEW.shipment_id AND component_key = NEW.component_key FOR UPDATE;
    IF v_existing_approved + NEW.amount_approved > v_paid THEN
      SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Approved refunds exceed actual paid component allocations';
    END IF;
  END IF;
END//

CREATE TRIGGER trg_scrc_totals_after_update
AFTER UPDATE ON shipment_cod_refund_components
FOR EACH ROW
BEGIN
  IF NOT (NEW.amount_approved <=> OLD.amount_approved) THEN
    UPDATE shipment_cod_refund_request_totals
      SET component_approved_total = component_approved_total + (COALESCE(NEW.amount_approved, 0.00) - COALESCE(OLD.amount_approved, 0.00))
      WHERE refund_request_id = NEW.refund_request_id;
  END IF;
END//

CREATE TRIGGER trg_scrc_integrity_before_delete
BEFORE DELETE ON shipment_cod_refund_components
FOR EACH ROW
BEGIN
  DECLARE v_req_status VARCHAR(32) DEFAULT NULL;
  SELECT status INTO v_req_status
    FROM shipment_cod_refund_requests WHERE id = OLD.refund_request_id FOR UPDATE;
  IF OLD.amount_approved IS NOT NULL OR v_req_status <> 'pending_approval' THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Approved or post-pending refund components cannot be deleted';
  END IF;
END//

CREATE TRIGGER trg_scrc_totals_after_delete
AFTER DELETE ON shipment_cod_refund_components
FOR EACH ROW
BEGIN
  DELETE FROM shipment_cod_refund_component_issue_totals WHERE refund_component_id = OLD.id;
  UPDATE shipment_cod_refund_request_totals
    SET component_requested_total = GREATEST(component_requested_total - OLD.amount_requested, 0.00)
    WHERE refund_request_id = OLD.refund_request_id;
END//

-- Validate append-only refund request events before insert and track request-level
-- event state in shipment_cod_refund_request_totals.
CREATE TRIGGER trg_scrre_integrity_before_insert
BEFORE INSERT ON shipment_cod_refund_request_events
FOR EACH ROW
BEGIN
  DECLARE v_req_shipment BIGINT UNSIGNED DEFAULT NULL;
  DECLARE v_req_order BIGINT UNSIGNED DEFAULT NULL;
  DECLARE v_req_status VARCHAR(32) DEFAULT NULL;
  DECLARE v_req_currency CHAR(3) CHARACTER SET ascii DEFAULT NULL;
  DECLARE v_user_role VARCHAR(32) DEFAULT NULL;
  DECLARE v_created_id BIGINT UNSIGNED DEFAULT NULL;
  DECLARE v_approved_id BIGINT UNSIGNED DEFAULT NULL;
  DECLARE v_rejected_id BIGINT UNSIGNED DEFAULT NULL;
  DECLARE v_cancelled_id BIGINT UNSIGNED DEFAULT NULL;
  DECLARE v_issued_id BIGINT UNSIGNED DEFAULT NULL;

  SELECT shipment_id, order_id, status, currency
    INTO v_req_shipment, v_req_order, v_req_status, v_req_currency
    FROM shipment_cod_refund_requests WHERE id = NEW.refund_request_id FOR UPDATE;
  IF v_req_status IS NULL OR NEW.shipment_id <> v_req_shipment OR NEW.order_id <> v_req_order THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Refund request event does not match parent obligation';
  END IF;

  SELECT role INTO v_user_role FROM users WHERE id = NEW.actor_user_id;
  IF v_user_role IS NULL THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Refund request event actor does not exist';
  END IF;

  IF NEW.refund_component_id IS NOT NULL AND NEW.currency <> v_req_currency THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Refund component event currency does not match obligation currency';
  END IF;

  INSERT IGNORE INTO shipment_cod_refund_request_totals (refund_request_id) VALUES (NEW.refund_request_id);
  SELECT created_event_id, approved_event_id, rejected_event_id, cancelled_event_id, issued_event_id
    INTO v_created_id, v_approved_id, v_rejected_id, v_cancelled_id, v_issued_id
    FROM shipment_cod_refund_request_totals WHERE refund_request_id = NEW.refund_request_id FOR UPDATE;

  IF NEW.event_type = 'created' THEN
    IF NEW.refund_component_id IS NOT NULL OR NEW.from_status IS NOT NULL OR NEW.to_status <> 'pending_approval'
      OR v_req_status <> 'pending_approval' OR v_created_id IS NOT NULL THEN
      SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Invalid refund created event';
    END IF;
  ELSEIF NEW.event_type = 'approved' THEN
    IF v_user_role <> 'admin' OR NEW.actor_role_snapshot <> 'admin'
      OR NEW.from_status <> 'pending_approval' OR NEW.to_status <> 'approved_pending_issue'
      OR v_req_status <> 'pending_approval' OR NEW.amount_after IS NULL OR NEW.amount_after <= 0 THEN
      SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Refund approval event requires an administrator and valid pending transition';
    END IF;
    IF NEW.refund_component_id IS NULL AND v_approved_id IS NOT NULL THEN
      SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Refund obligation already has an approval event';
    END IF;
  ELSEIF NEW.event_type = 'rejected' THEN
    IF v_user_role <> 'admin' OR NEW.actor_role_snapshot <> 'admin'
      OR NEW.from_status <> 'pending_approval' OR NEW.to_status <> 'rejected'
      OR v_req_status <> 'pending_approval' THEN
      SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Refund rejection event requires an administrator and valid pending transition';
    END IF;
    IF NEW.refund_component_id IS NULL AND v_rejected_id IS NOT NULL THEN
      SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Refund obligation already has a rejection event';
    END IF;
  ELSEIF NEW.event_type = 'cancelled' THEN
    IF NEW.refund_component_id IS NOT NULL OR NEW.from_status <> 'pending_approval' OR NEW.to_status <> 'cancelled'
      OR v_req_status <> 'pending_approval' OR v_cancelled_id IS NOT NULL THEN
      SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Refund cancellation event requires a pending obligation';
    END IF;
  ELSEIF NEW.event_type = 'partially_issued' THEN
    IF v_user_role <> 'admin' OR NEW.actor_role_snapshot <> 'admin'
      OR NEW.from_status NOT IN ('approved_pending_issue','partially_issued') OR NEW.to_status <> 'partially_issued'
      OR v_req_status NOT IN ('approved_pending_issue','partially_issued') OR v_issued_id IS NOT NULL THEN
      SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Invalid partial refund issue event';
    END IF;
  ELSEIF NEW.event_type = 'issued' THEN
    IF v_user_role <> 'admin' OR NEW.actor_role_snapshot <> 'admin'
      OR NEW.from_status NOT IN ('approved_pending_issue','partially_issued') OR NEW.to_status <> 'issued'
      OR v_req_status NOT IN ('approved_pending_issue','partially_issued') THEN
      SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Invalid full refund issue event';
    END IF;
    IF NEW.refund_component_id IS NULL AND v_issued_id IS NOT NULL THEN
      SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Refund obligation already has a full issue event';
    END IF;
  ELSE
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Unsupported refund request event type';
  END IF;
END//

CREATE TRIGGER trg_scrre_event_state_after_insert
AFTER INSERT ON shipment_cod_refund_request_events
FOR EACH ROW
BEGIN
  IF NEW.refund_component_id IS NULL THEN
    INSERT IGNORE INTO shipment_cod_refund_request_totals (refund_request_id) VALUES (NEW.refund_request_id);
    IF NEW.event_type = 'created' THEN
      UPDATE shipment_cod_refund_request_totals SET created_event_id = NEW.id WHERE refund_request_id = NEW.refund_request_id;
    ELSEIF NEW.event_type = 'approved' THEN
      UPDATE shipment_cod_refund_request_totals SET approved_event_id = NEW.id WHERE refund_request_id = NEW.refund_request_id;
    ELSEIF NEW.event_type = 'rejected' THEN
      UPDATE shipment_cod_refund_request_totals SET rejected_event_id = NEW.id WHERE refund_request_id = NEW.refund_request_id;
    ELSEIF NEW.event_type = 'cancelled' THEN
      UPDATE shipment_cod_refund_request_totals SET cancelled_event_id = NEW.id WHERE refund_request_id = NEW.refund_request_id;
    ELSEIF NEW.event_type = 'partially_issued' THEN
      UPDATE shipment_cod_refund_request_totals SET last_issue_event_id = NEW.id WHERE refund_request_id = NEW.refund_request_id;
    ELSEIF NEW.event_type = 'issued' THEN
      UPDATE shipment_cod_refund_request_totals
        SET last_issue_event_id = NEW.id, issued_event_id = NEW.id
        WHERE refund_request_id = NEW.refund_request_id;
    END IF;
  END IF;
END//

-- Replace D.4 refund obligation update guard: freeze immutable fields, enforce
-- state machine, require admin approval and matching immutable events, and
-- block premature issued status.
DROP TRIGGER IF EXISTS trg_scrr_approval_guard_before_update//
CREATE TRIGGER trg_scrr_approval_guard_before_update
BEFORE UPDATE ON shipment_cod_refund_requests
FOR EACH ROW
BEGIN
  DECLARE v_locked_shipment BIGINT UNSIGNED DEFAULT NULL;
  DECLARE v_adjustment_amount DECIMAL(10,2) DEFAULT NULL;
  DECLARE v_adjustment_type VARCHAR(32) DEFAULT NULL;
  DECLARE v_adjustment_status VARCHAR(32) DEFAULT NULL;
  DECLARE v_customer_status VARCHAR(32) DEFAULT NULL;
  DECLARE v_customer_amount DECIMAL(10,2) DEFAULT NULL;
  DECLARE v_customer_currency CHAR(3) CHARACTER SET ascii DEFAULT NULL;
  DECLARE v_cust_approved_total DECIMAL(12,2) DEFAULT 0.00;
  DECLARE v_requested_components DECIMAL(12,2) DEFAULT 0.00;
  DECLARE v_approved_components DECIMAL(12,2) DEFAULT 0.00;
  DECLARE v_issued_total DECIMAL(12,2) DEFAULT 0.00;
  DECLARE v_approved_event_id BIGINT UNSIGNED DEFAULT NULL;
  DECLARE v_rejected_event_id BIGINT UNSIGNED DEFAULT NULL;
  DECLARE v_cancelled_event_id BIGINT UNSIGNED DEFAULT NULL;
  DECLARE v_last_issue_event_id BIGINT UNSIGNED DEFAULT NULL;
  DECLARE v_issued_event_id BIGINT UNSIGNED DEFAULT NULL;
  DECLARE v_approver_role VARCHAR(32) DEFAULT NULL;
  DECLARE v_event_count INT DEFAULT 0;
  DECLARE v_invalid_basis INT DEFAULT 0;

  IF NEW.shipment_id <> OLD.shipment_id OR NEW.order_id <> OLD.order_id
    OR NEW.source_adjustment_id <> OLD.source_adjustment_id
    OR NEW.source_refund_request_id <> OLD.source_refund_request_id
    OR NEW.amount_requested <> OLD.amount_requested OR NEW.currency <> OLD.currency
    OR NEW.requested_by <> OLD.requested_by
    OR NEW.requested_by_name_snapshot <> OLD.requested_by_name_snapshot
    OR NEW.requested_at <> OLD.requested_at OR NEW.request_key <> OLD.request_key THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Refund obligation identity and requested fields are immutable';
  END IF;

  IF OLD.status IN ('issued','rejected','cancelled') THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Terminal refund obligation cannot be modified';
  END IF;

  IF OLD.status IN ('approved_pending_issue','partially_issued') THEN
    IF NOT (NEW.amount_approved <=> OLD.amount_approved) OR NOT (NEW.approved_by <=> OLD.approved_by)
      OR NOT (NEW.approved_at <=> OLD.approved_at)
      OR NOT (NEW.approved_by_name_snapshot <=> OLD.approved_by_name_snapshot) THEN
      SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Approved refund obligation amount and approver are immutable';
    END IF;
  END IF;

  IF NEW.status <> OLD.status THEN
    SELECT component_requested_total, component_approved_total, issued_total,
           approved_event_id, rejected_event_id, cancelled_event_id, last_issue_event_id, issued_event_id
      INTO v_requested_components, v_approved_components, v_issued_total,
           v_approved_event_id, v_rejected_event_id, v_cancelled_event_id, v_last_issue_event_id, v_issued_event_id
      FROM shipment_cod_refund_request_totals WHERE refund_request_id = NEW.id FOR UPDATE;

    IF OLD.status = 'pending_approval' AND NEW.status = 'approved_pending_issue' THEN
      SELECT role INTO v_approver_role FROM users WHERE id = NEW.approved_by;
      IF v_approver_role IS NULL OR v_approver_role <> 'admin'
        OR NEW.approved_by IS NULL OR NEW.approved_at IS NULL OR NEW.approved_by_name_snapshot IS NULL THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Refund approval requires an authorized administrator';
      END IF;

      SELECT COUNT(*) INTO v_event_count
        FROM shipment_cod_refund_request_events
        WHERE id = v_approved_event_id AND refund_request_id = NEW.id
          AND refund_component_id IS NULL AND event_type = 'approved'
          AND from_status = 'pending_approval' AND to_status = 'approved_pending_issue'
          AND actor_user_id = NEW.approved_by AND actor_role_snapshot = 'admin'
          AND occurred_at = NEW.approved_at AND amount_after = NEW.amount_approved;
      IF v_event_count = 0 THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Refund approval requires matching immutable approval event evidence';
      END IF;

      SELECT status, requested_amount, currency
        INTO v_customer_status, v_customer_amount, v_customer_currency
        FROM refund_requests
        WHERE id = NEW.source_refund_request_id AND order_id = NEW.order_id AND customer_id = NEW.requested_by
        FOR UPDATE;
      SELECT approved_amount_total INTO v_cust_approved_total
        FROM shipment_cod_refund_customer_request_totals
        WHERE source_refund_request_id = NEW.source_refund_request_id FOR UPDATE;
      SELECT shipment_id INTO v_locked_shipment FROM shipment_cod_accounts
        WHERE shipment_id = NEW.shipment_id FOR UPDATE;
      SELECT amount, adjustment_type, status
        INTO v_adjustment_amount, v_adjustment_type, v_adjustment_status
        FROM shipment_cod_adjustments
        WHERE id = NEW.source_adjustment_id AND shipment_id = NEW.shipment_id FOR UPDATE;

      IF v_adjustment_amount IS NULL OR v_adjustment_type <> 'reduce_due' OR v_adjustment_status <> 'approved'
        OR v_customer_status <> 'approved' OR v_customer_amount IS NULL OR v_customer_currency <> NEW.currency
        OR NEW.amount_approved IS NULL OR NEW.amount_approved > v_adjustment_amount
        OR NEW.amount_approved > v_customer_amount OR v_cust_approved_total + NEW.amount_approved > v_customer_amount
        OR v_requested_components <> NEW.amount_requested OR v_approved_components <> NEW.amount_approved THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Refund approval does not match approved request, due reduction, or component totals';
      END IF;

      SELECT COUNT(*) INTO v_invalid_basis
        FROM shipment_cod_refund_components c
        LEFT JOIN shipment_cod_component_allocation_totals paid
          ON paid.shipment_id = c.shipment_id AND paid.component_key = c.component_key
        LEFT JOIN shipment_cod_refund_component_totals used
          ON used.shipment_id = c.shipment_id AND used.component_key = c.component_key
        WHERE c.refund_request_id = NEW.id
          AND (c.amount_approved IS NULL
            OR c.amount_approved + COALESCE(used.approved_amount, 0.00) > COALESCE(paid.allocated_amount, 0.00));
      IF v_invalid_basis > 0 THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Approved refund obligations exceed actual paid component allocations';
      END IF;

    ELSEIF OLD.status = 'pending_approval' AND NEW.status = 'rejected' THEN
      IF NEW.amount_approved IS NOT NULL OR NEW.approved_by IS NOT NULL
        OR NEW.approved_at IS NOT NULL OR NEW.approved_by_name_snapshot IS NOT NULL THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Rejected refund obligation cannot carry approval fields';
      END IF;
      SELECT COUNT(*) INTO v_event_count
        FROM shipment_cod_refund_request_events
        WHERE id = v_rejected_event_id AND refund_request_id = NEW.id
          AND refund_component_id IS NULL AND event_type = 'rejected'
          AND from_status = 'pending_approval' AND to_status = 'rejected'
          AND actor_role_snapshot = 'admin';
      IF v_event_count = 0 THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Refund rejection requires immutable administrator event evidence';
      END IF;

    ELSEIF OLD.status = 'pending_approval' AND NEW.status = 'cancelled' THEN
      IF NEW.amount_approved IS NOT NULL OR NEW.approved_by IS NOT NULL
        OR NEW.approved_at IS NOT NULL OR NEW.approved_by_name_snapshot IS NOT NULL THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Cancelled refund obligation cannot carry approval fields';
      END IF;
      SELECT COUNT(*) INTO v_event_count
        FROM shipment_cod_refund_request_events
        WHERE id = v_cancelled_event_id AND refund_request_id = NEW.id
          AND refund_component_id IS NULL AND event_type = 'cancelled'
          AND from_status = 'pending_approval' AND to_status = 'cancelled';
      IF v_event_count = 0 THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Refund cancellation requires immutable event evidence';
      END IF;

    ELSEIF OLD.status IN ('approved_pending_issue','partially_issued') AND NEW.status = 'partially_issued' THEN
      IF v_issued_total <= 0.00 OR v_issued_total >= NEW.amount_approved THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Partial issue status requires issued amount greater than zero and less than approved amount';
      END IF;
      SELECT COUNT(*) INTO v_event_count
        FROM shipment_cod_refund_request_events
        WHERE id = v_last_issue_event_id AND refund_request_id = NEW.id
          AND refund_component_id IS NULL AND event_type = 'partially_issued'
          AND from_status = OLD.status AND to_status = 'partially_issued'
          AND actor_role_snapshot = 'admin';
      IF v_event_count = 0 THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Partial refund status requires immutable issue event evidence';
      END IF;

    ELSEIF OLD.status IN ('approved_pending_issue','partially_issued') AND NEW.status = 'issued' THEN
      IF v_issued_total <> NEW.amount_approved THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Full issue status requires actual issued events equal to approved amount';
      END IF;
      SELECT COUNT(*) INTO v_event_count
        FROM shipment_cod_refund_request_events
        WHERE id = v_issued_event_id AND refund_request_id = NEW.id
          AND refund_component_id IS NULL AND event_type = 'issued'
          AND from_status = OLD.status AND to_status = 'issued'
          AND actor_role_snapshot = 'admin';
      IF v_event_count = 0 THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Full refund status requires immutable issue event evidence';
      END IF;

    ELSE
      SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Unsupported refund obligation status transition';
    END IF;
  END IF;
END//

CREATE TRIGGER trg_scrr_totals_after_update
AFTER UPDATE ON shipment_cod_refund_requests
FOR EACH ROW
BEGIN
  IF OLD.status = 'pending_approval' AND NEW.status = 'approved_pending_issue' THEN
    UPDATE shipment_cod_refund_customer_request_totals
      SET approved_amount_total = approved_amount_total + NEW.amount_approved
      WHERE source_refund_request_id = NEW.source_refund_request_id;
    INSERT INTO shipment_cod_refund_component_totals (
      shipment_id, component_key, component_type, order_item_id, approved_amount, issued_amount
    )
    SELECT
      c.shipment_id, c.component_key, c.component_type, c.order_item_id, c.amount_approved, 0.00
    FROM shipment_cod_refund_components c
    WHERE c.refund_request_id = NEW.id
    ON DUPLICATE KEY UPDATE
      approved_amount = approved_amount + VALUES(approved_amount);
  ELSEIF OLD.status = 'pending_approval' AND NEW.status IN ('rejected','cancelled') THEN
    UPDATE shipment_cod_refund_customer_request_totals
      SET requested_amount_total = GREATEST(requested_amount_total - OLD.amount_requested, 0.00)
      WHERE source_refund_request_id = NEW.source_refund_request_id;
  END IF;
END//

-- Replace D.4 refund issue guard: lock derived component/issue/paid totals
-- instead of querying shipment_cod_refund_events or shipment_cod_collection_allocations
-- directly, and require administrator issuer authorization.
DROP TRIGGER IF EXISTS trg_scre_paid_cap_before_insert//
CREATE TRIGGER trg_scre_paid_cap_before_insert
BEFORE INSERT ON shipment_cod_refund_events
FOR EACH ROW
BEGIN
  DECLARE v_request_status VARCHAR(32) DEFAULT NULL;
  DECLARE v_comp_approved DECIMAL(10,2) DEFAULT NULL;
  DECLARE v_type VARCHAR(32) DEFAULT NULL;
  DECLARE v_item BIGINT UNSIGNED DEFAULT NULL;
  DECLARE v_shipment BIGINT UNSIGNED DEFAULT NULL;
  DECLARE v_key VARCHAR(64) DEFAULT NULL;
  DECLARE v_issuer_role VARCHAR(32) DEFAULT NULL;
  DECLARE v_comp_issued DECIMAL(12,2) DEFAULT 0.00;
  DECLARE v_paid DECIMAL(12,2) DEFAULT 0.00;
  DECLARE v_basis_approved DECIMAL(12,2) DEFAULT 0.00;
  DECLARE v_basis_issued DECIMAL(12,2) DEFAULT 0.00;

  SELECT role INTO v_issuer_role FROM users WHERE id = NEW.issued_by;
  IF v_issuer_role IS NULL OR v_issuer_role <> 'admin' OR NEW.issued_by_role_snapshot <> 'admin' THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Refund issuance requires an authorized administrator';
  END IF;

  SELECT status INTO v_request_status
    FROM shipment_cod_refund_requests WHERE id = NEW.refund_request_id FOR UPDATE;
  SELECT amount_approved, component_type, order_item_id, shipment_id, component_key
    INTO v_comp_approved, v_type, v_item, v_shipment, v_key
    FROM shipment_cod_refund_components
    WHERE id = NEW.refund_component_id AND refund_request_id = NEW.refund_request_id
    FOR UPDATE;
  IF v_comp_approved IS NULL OR v_request_status NOT IN ('approved_pending_issue','partially_issued') THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Refund obligation is not approved for issuance';
  END IF;

  SELECT shipment_id INTO v_shipment FROM shipment_cod_accounts
    WHERE shipment_id = v_shipment FOR UPDATE;

  INSERT IGNORE INTO shipment_cod_refund_component_issue_totals (refund_component_id, issued_amount)
    VALUES (NEW.refund_component_id, 0.00);
  SELECT issued_amount INTO v_comp_issued
    FROM shipment_cod_refund_component_issue_totals
    WHERE refund_component_id = NEW.refund_component_id FOR UPDATE;
  IF v_comp_issued + NEW.amount_refunded > v_comp_approved THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Refund exceeds approved component amount';
  END IF;

  SELECT COALESCE(allocated_amount, 0.00) INTO v_paid
    FROM shipment_cod_component_allocation_totals
    WHERE shipment_id = v_shipment AND component_key = v_key FOR UPDATE;
  SELECT approved_amount, issued_amount INTO v_basis_approved, v_basis_issued
    FROM shipment_cod_refund_component_totals
    WHERE shipment_id = v_shipment AND component_key = v_key FOR UPDATE;

  IF v_basis_issued IS NULL OR v_basis_issued + NEW.amount_refunded > v_basis_approved THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Refund exceeds approved component basis';
  END IF;
  IF v_basis_issued + NEW.amount_refunded > v_paid THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Refund exceeds actual paid component allocations';
  END IF;
END//

CREATE TRIGGER trg_scre_totals_after_insert
AFTER INSERT ON shipment_cod_refund_events
FOR EACH ROW
BEGIN
  UPDATE shipment_cod_refund_component_issue_totals
    SET issued_amount = issued_amount + NEW.amount_refunded
    WHERE refund_component_id = NEW.refund_component_id;
  UPDATE shipment_cod_refund_component_totals
    SET issued_amount = issued_amount + NEW.amount_refunded
    WHERE shipment_id = NEW.shipment_id AND component_key = NEW.component_key;
  UPDATE shipment_cod_refund_request_totals
    SET issued_total = issued_total + NEW.amount_refunded
    WHERE refund_request_id = NEW.refund_request_id;
END//

-- Source record protection: prevent destructive mutations to refund_requests
-- and shipment_cod_adjustments once referenced by refund obligations.
CREATE TRIGGER trg_refund_requests_source_before_update
BEFORE UPDATE ON refund_requests
FOR EACH ROW
BEGIN
  DECLARE v_linked_count INT DEFAULT 0;
  DECLARE v_req_total DECIMAL(12,2) DEFAULT 0.00;
  DECLARE v_app_total DECIMAL(12,2) DEFAULT 0.00;
  SELECT COUNT(*) INTO v_linked_count
    FROM shipment_cod_refund_requests WHERE source_refund_request_id = OLD.id;
  IF v_linked_count > 0 THEN
    IF NEW.order_id <> OLD.order_id OR NEW.customer_id <> OLD.customer_id
      OR NOT (NEW.currency <=> OLD.currency) THEN
      SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Linked customer refund request identity and currency are immutable';
    END IF;
    IF OLD.status = 'approved' AND NEW.status <> 'approved' THEN
      SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Approved customer refund request linked to obligations cannot change status';
    END IF;
    SELECT requested_amount_total, approved_amount_total INTO v_req_total, v_app_total
      FROM shipment_cod_refund_customer_request_totals WHERE source_refund_request_id = OLD.id FOR UPDATE;
    IF NEW.requested_amount IS NULL OR NEW.requested_amount < GREATEST(v_req_total, v_app_total) THEN
      SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Customer refund request amount cannot be reduced below linked obligations';
    END IF;
  END IF;
END//

CREATE TRIGGER trg_refund_requests_source_before_delete
BEFORE DELETE ON refund_requests
FOR EACH ROW
BEGIN
  DECLARE v_linked_count INT DEFAULT 0;
  SELECT COUNT(*) INTO v_linked_count
    FROM shipment_cod_refund_requests WHERE source_refund_request_id = OLD.id;
  IF v_linked_count > 0 THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Customer refund request linked to refund obligations cannot be deleted';
  END IF;
END//

CREATE TRIGGER trg_scodadj_source_before_update
BEFORE UPDATE ON shipment_cod_adjustments
FOR EACH ROW
BEGIN
  DECLARE v_linked_count INT DEFAULT 0;
  DECLARE v_max_obligation DECIMAL(10,2) DEFAULT 0.00;
  SELECT COUNT(*), COALESCE(MAX(GREATEST(amount_requested, COALESCE(amount_approved, 0.00))), 0.00)
    INTO v_linked_count, v_max_obligation
    FROM shipment_cod_refund_requests
    WHERE source_adjustment_id = OLD.id AND status NOT IN ('rejected','cancelled');
  IF v_linked_count > 0 THEN
    IF NEW.shipment_id <> OLD.shipment_id OR NEW.adjustment_type <> OLD.adjustment_type
      OR NOT (NEW.order_item_id <=> OLD.order_item_id)
      OR NOT (NEW.source_fulfillment_event_id <=> OLD.source_fulfillment_event_id)
      OR NOT (NEW.source_destination_revision_fee_id <=> OLD.source_destination_revision_fee_id)
      OR NEW.approval_mode <> OLD.approval_mode OR NEW.created_by <> OLD.created_by
      OR NEW.request_key <> OLD.request_key THEN
      SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'COD adjustment linked to refund obligations cannot change identity or type';
    END IF;
    IF OLD.status = 'approved' AND NEW.status <> 'approved' THEN
      SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Approved COD adjustment linked to refund obligations cannot be reverted';
    END IF;
    IF NEW.amount < v_max_obligation THEN
      SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'COD adjustment amount cannot be reduced below linked refund obligation';
    END IF;
  END IF;
END//

CREATE TRIGGER trg_scodadj_source_before_delete
BEFORE DELETE ON shipment_cod_adjustments
FOR EACH ROW
BEGIN
  DECLARE v_linked_count INT DEFAULT 0;
  SELECT COUNT(*) INTO v_linked_count
    FROM shipment_cod_refund_requests WHERE source_adjustment_id = OLD.id;
  IF v_linked_count > 0 THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'COD adjustment linked to refund obligations cannot be deleted';
  END IF;
END//

DELIMITER ;

-- Bookify Phase 2.5D Remediation Batch 2: driver remittance integrity.
-- Apply after Phase 2.5D.1-.4 and Remediation Batch 1.
-- MariaDB 10.4.32 / InnoDB. One-time additive migration; preserves all ledgers.

-- New allocation rows carry the shipment/batch currency. Existing rows stay NULL
-- rather than having financial provenance inferred during migration.
ALTER TABLE cod_remittance_batches
  ADD UNIQUE KEY uq_crb_id_currency (id, currency);

ALTER TABLE cod_remittance_allocations
  ADD COLUMN currency CHAR(3) CHARACTER SET ascii NULL AFTER amount_allocated,
  ADD KEY idx_cra_batch_currency (batch_id, currency),
  ADD KEY idx_cra_shipment_currency (shipment_id, currency),
  ADD CONSTRAINT fk_cra_batch_currency FOREIGN KEY (batch_id, currency)
    REFERENCES cod_remittance_batches (id, currency) ON DELETE RESTRICT ON UPDATE RESTRICT,
  ADD CONSTRAINT fk_cra_shipment_currency FOREIGN KEY (shipment_id, currency)
    REFERENCES order_shipments (id, currency) ON DELETE RESTRICT ON UPDATE RESTRICT;

ALTER TABLE cod_reconciliation_events
  ADD COLUMN actor_capability ENUM('delivery_driver','cash_handler','delivery_dispatcher') NULL AFTER actor_user_id,
  ADD COLUMN submission_slot TINYINT NULL AFTER finalized_slot,
  ADD COLUMN receipt_slot TINYINT NULL AFTER submission_slot,
  ADD UNIQUE KEY uq_cre_batch_submission (batch_id, submission_slot),
  ADD UNIQUE KEY uq_cre_batch_receipt (batch_id, receipt_slot),
  ADD KEY idx_cre_actor_capability (actor_user_id, actor_capability),
  ADD CONSTRAINT chk_cre_submission_slot CHECK (submission_slot IS NULL OR submission_slot = 1),
  ADD CONSTRAINT chk_cre_receipt_slot CHECK (receipt_slot IS NULL OR receipt_slot = 1),
  ADD CONSTRAINT fk_cre_actor_capability FOREIGN KEY (actor_user_id, actor_capability)
    REFERENCES delivery_staff_capabilities (user_id, capability) ON DELETE RESTRICT ON UPDATE RESTRICT;

-- Trigger-time submission/receipt lookups use this derived state table instead
-- of reading cod_reconciliation_events from a trigger on that same table.
CREATE TABLE cod_remittance_batch_event_state (
  batch_id BIGINT UNSIGNED NOT NULL,
  batch_submitted_event_id BIGINT UNSIGNED NULL,
  cash_received_event_id BIGINT UNSIGNED NULL,
  updated_at DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP ON UPDATE CURRENT_TIMESTAMP,
  PRIMARY KEY (batch_id),
  UNIQUE KEY uq_crbes_submitted_event (batch_submitted_event_id),
  UNIQUE KEY uq_crbes_received_event (cash_received_event_id),
  CONSTRAINT fk_crbes_batch FOREIGN KEY (batch_id)
    REFERENCES cod_remittance_batches (id) ON DELETE RESTRICT ON UPDATE RESTRICT
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

INSERT INTO cod_remittance_batch_event_state (batch_id, batch_submitted_event_id, cash_received_event_id)
SELECT b.id, s.id, r.id
FROM cod_remittance_batches b
LEFT JOIN (
  SELECT batch_id, MIN(id) AS id FROM cod_reconciliation_events
  WHERE event_type = 'batch_submitted' GROUP BY batch_id
) s ON s.batch_id = b.id
LEFT JOIN (
  SELECT batch_id, MIN(id) AS id FROM cod_reconciliation_events
  WHERE event_type = 'cash_received' GROUP BY batch_id
) r ON r.batch_id = b.id;

-- Current-read lock rows serialize both dimensions of allocation limits. The
-- one-time backfill contains derived sums only; no remittance events are made.
CREATE TABLE cod_remittance_collection_allocation_totals (
  collection_event_id BIGINT UNSIGNED NOT NULL,
  allocated_amount DECIMAL(12,2) NOT NULL DEFAULT 0.00,
  updated_at DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP ON UPDATE CURRENT_TIMESTAMP,
  PRIMARY KEY (collection_event_id),
  CONSTRAINT chk_crcat_amount CHECK (allocated_amount >= 0),
  CONSTRAINT fk_crcat_collection FOREIGN KEY (collection_event_id)
    REFERENCES shipment_cod_collection_events (id) ON DELETE RESTRICT ON UPDATE RESTRICT
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

CREATE TABLE cod_remittance_batch_allocation_totals (
  batch_id BIGINT UNSIGNED NOT NULL,
  allocated_amount DECIMAL(12,2) NOT NULL DEFAULT 0.00,
  updated_at DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP ON UPDATE CURRENT_TIMESTAMP,
  PRIMARY KEY (batch_id),
  CONSTRAINT chk_crbat_amount CHECK (allocated_amount >= 0),
  CONSTRAINT fk_crbat_batch FOREIGN KEY (batch_id)
    REFERENCES cod_remittance_batches (id) ON DELETE RESTRICT ON UPDATE RESTRICT
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

INSERT INTO cod_remittance_collection_allocation_totals (collection_event_id, allocated_amount)
SELECT e.id, COALESCE(SUM(CASE WHEN b.status <> 'void' THEN a.amount_allocated ELSE 0.00 END), 0.00)
FROM shipment_cod_collection_events e
LEFT JOIN cod_remittance_allocations a ON a.collection_event_id = e.id
LEFT JOIN cod_remittance_batches b ON b.id = a.batch_id
GROUP BY e.id;

INSERT INTO cod_remittance_batch_allocation_totals (batch_id, allocated_amount)
SELECT b.id, COALESCE(SUM(CASE WHEN b.status <> 'void' THEN a.amount_allocated ELSE 0.00 END), 0.00)
FROM cod_remittance_batches b
LEFT JOIN cod_remittance_allocations a ON a.batch_id = b.id
GROUP BY b.id;

DELIMITER //

CREATE TRIGGER trg_crb_integrity_before_insert BEFORE INSERT ON cod_remittance_batches
FOR EACH ROW
BEGIN
  IF NEW.status <> 'submitted' OR NEW.received_amount IS NOT NULL OR NEW.received_by IS NOT NULL
    OR NEW.received_at IS NOT NULL OR NEW.reviewed_by IS NOT NULL OR NEW.reviewed_at IS NOT NULL THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Remittance batches must begin submitted without receipt or review fields';
  END IF;
  IF NEW.submitted_by_capability IS NULL AND NEW.submitted_by_user_id <> NEW.driver_user_id THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'A driver-submitted batch must be submitted by its accountable driver';
  END IF;
END//

-- Replace the D.4 source-only guard with a serialized check of both the source
-- collection's unremitted balance and the target batch's declared amount.
DROP TRIGGER IF EXISTS trg_cra_limit_before_insert//
CREATE TRIGGER trg_cra_limit_before_insert BEFORE INSERT ON cod_remittance_allocations
FOR EACH ROW
BEGIN
  DECLARE v_collected DECIMAL(10,2) DEFAULT NULL;
  DECLARE v_batch_allocated DECIMAL(12,2) DEFAULT 0.00;
  DECLARE v_event_allocated DECIMAL(12,2) DEFAULT 0.00;
  DECLARE v_declared DECIMAL(10,2) DEFAULT NULL;
  DECLARE v_batch_currency CHAR(3) CHARACTER SET ascii DEFAULT NULL;
  DECLARE v_shipment_currency CHAR(3) CHARACTER SET ascii DEFAULT NULL;
  DECLARE v_batch_status VARCHAR(32) DEFAULT NULL;
  DECLARE v_submission_event_id BIGINT UNSIGNED DEFAULT NULL;
  DECLARE v_receipt_event_id BIGINT UNSIGNED DEFAULT NULL;

  SELECT declared_amount, currency, status
    INTO v_declared, v_batch_currency, v_batch_status
    FROM cod_remittance_batches WHERE id = NEW.batch_id FOR UPDATE;
  IF v_declared IS NULL OR v_batch_status <> 'submitted' THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Remittance batch is unavailable for allocation';
  END IF;

  SELECT amount_collected INTO v_collected
    FROM shipment_cod_collection_events
    WHERE id = NEW.collection_event_id AND shipment_id = NEW.shipment_id
      AND collector_driver_user_id = NEW.driver_user_id FOR UPDATE;
  IF v_collected IS NULL THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Collection, shipment, or driver does not match';
  END IF;

  SELECT currency INTO v_shipment_currency FROM order_shipments
    WHERE id = NEW.shipment_id FOR UPDATE;
  IF NEW.currency IS NULL OR NEW.currency <> v_batch_currency OR NEW.currency <> v_shipment_currency THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Remittance allocation currency does not match batch and shipment';
  END IF;

  SET v_submission_event_id = NULL;
  SELECT batch_submitted_event_id INTO v_submission_event_id FROM cod_remittance_batch_event_state
    WHERE batch_id = NEW.batch_id FOR UPDATE;
  IF v_submission_event_id IS NOT NULL THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Submitted remittance allocations are frozen';
  END IF;

  INSERT IGNORE INTO cod_remittance_batch_allocation_totals (batch_id, allocated_amount)
    VALUES (NEW.batch_id, 0.00);
  SELECT allocated_amount INTO v_batch_allocated FROM cod_remittance_batch_allocation_totals
    WHERE batch_id = NEW.batch_id FOR UPDATE;
  IF v_batch_allocated + NEW.amount_allocated > v_declared THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Remittance allocations exceed the batch declared amount';
  END IF;

  INSERT IGNORE INTO cod_remittance_collection_allocation_totals (collection_event_id, allocated_amount)
    VALUES (NEW.collection_event_id, 0.00);
  SELECT allocated_amount INTO v_event_allocated FROM cod_remittance_collection_allocation_totals
    WHERE collection_event_id = NEW.collection_event_id FOR UPDATE;
  IF v_event_allocated + NEW.amount_allocated > v_collected THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Remittance exceeds unremitted collection amount';
  END IF;
END//

CREATE TRIGGER trg_cra_totals_after_insert AFTER INSERT ON cod_remittance_allocations
FOR EACH ROW
BEGIN
  UPDATE cod_remittance_batch_allocation_totals
    SET allocated_amount = allocated_amount + NEW.amount_allocated WHERE batch_id = NEW.batch_id;
  UPDATE cod_remittance_collection_allocation_totals
    SET allocated_amount = allocated_amount + NEW.amount_allocated WHERE collection_event_id = NEW.collection_event_id;
END//

CREATE TRIGGER trg_cre_event_state_after_insert AFTER INSERT ON cod_reconciliation_events
FOR EACH ROW
BEGIN
  INSERT IGNORE INTO cod_remittance_batch_event_state (batch_id) VALUES (NEW.batch_id);
  IF NEW.event_type = 'batch_submitted' THEN
    UPDATE cod_remittance_batch_event_state SET batch_submitted_event_id = NEW.id
      WHERE batch_id = NEW.batch_id AND batch_submitted_event_id IS NULL;
  ELSEIF NEW.event_type = 'cash_received' THEN
    UPDATE cod_remittance_batch_event_state SET cash_received_event_id = NEW.id
      WHERE batch_id = NEW.batch_id AND cash_received_event_id IS NULL;
  END IF;
END//

-- Only reconciliation events may move a batch through receipt/final states.
-- Receipt identity and amount are checked against immutable cash_received evidence.
CREATE TRIGGER trg_crb_integrity_before_update BEFORE UPDATE ON cod_remittance_batches
FOR EACH ROW
BEGIN
  DECLARE v_event_count INT DEFAULT 0;
  DECLARE v_event_actor INT UNSIGNED DEFAULT NULL;
  DECLARE v_event_amount DECIMAL(10,2) DEFAULT NULL;
  DECLARE v_event_time DATETIME DEFAULT NULL;
  DECLARE v_allocated DECIMAL(12,2) DEFAULT 0.00;
  DECLARE v_open_discrepancies INT DEFAULT 0;
  DECLARE v_submitted_count INT DEFAULT 0;

  IF NEW.driver_user_id <> OLD.driver_user_id OR NEW.driver_capability <> OLD.driver_capability
    OR NEW.declared_amount <> OLD.declared_amount OR NEW.currency <> OLD.currency
    OR NEW.submitted_at <> OLD.submitted_at OR NEW.submitted_by_user_id <> OLD.submitted_by_user_id
    OR NOT (NEW.submitted_by_capability <=> OLD.submitted_by_capability)
    OR NEW.driver_name_snapshot <> OLD.driver_name_snapshot
    OR NEW.submitted_by_name_snapshot <> OLD.submitted_by_name_snapshot
    OR NEW.submitted_by_role_snapshot <> OLD.submitted_by_role_snapshot THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Remittance declaration identity and amount are immutable';
  END IF;

  IF OLD.status = 'void' AND NEW.status <> 'void' THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Voided remittance batches cannot be reopened';
  END IF;

  IF NOT (NEW.received_amount <=> OLD.received_amount)
    OR NOT (NEW.received_by <=> OLD.received_by) OR NOT (NEW.received_at <=> OLD.received_at) THEN
    IF OLD.received_amount IS NOT NULL OR NEW.received_amount IS NULL OR NEW.received_by IS NULL OR NEW.received_at IS NULL THEN
      SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Cash-handler receipt evidence is immutable once recorded';
    END IF;
    SELECT COUNT(*), MAX(actor_user_id), MAX(received_amount), MAX(occurred_at)
      INTO v_event_count, v_event_actor, v_event_amount, v_event_time
      FROM cod_reconciliation_events
      WHERE batch_id = NEW.id AND event_type = 'cash_received' AND receipt_slot = 1
        AND actor_capability = 'cash_handler';
    IF v_event_count <> 1 OR v_event_actor <> NEW.received_by
      OR v_event_amount <> NEW.received_amount OR v_event_time <> NEW.received_at THEN
      SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Batch receipt must match immutable cash-handler confirmation';
    END IF;
    IF (NEW.received_amount = NEW.declared_amount AND NEW.status <> 'reconciliation_pending')
      OR (NEW.received_amount <> NEW.declared_amount AND NEW.status <> 'discrepancy') THEN
      SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Receipt amount must determine the matching or discrepancy batch state';
    END IF;
  END IF;

  IF NEW.status <> OLD.status THEN
    IF NEW.status = 'reconciliation_pending' THEN
      IF NEW.received_amount IS NULL OR NEW.received_amount <> NEW.declared_amount THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Only a matching cash receipt can enter reconciliation';
      END IF;
      SELECT COUNT(*) INTO v_submitted_count FROM cod_reconciliation_events
        WHERE batch_id = NEW.id AND event_type = 'batch_submitted' AND submission_slot = 1;
      SELECT allocated_amount INTO v_allocated FROM cod_remittance_batch_allocation_totals
        WHERE batch_id = NEW.id FOR UPDATE;
      IF v_submitted_count = 0 OR v_allocated <> NEW.declared_amount THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Receipt cannot be finalized before complete allocation submission';
      END IF;
      SELECT COUNT(*) INTO v_event_count FROM cod_reconciliation_events
        WHERE batch_id = NEW.id AND event_type = 'cash_received' AND receipt_slot = 1
          AND actor_capability = 'cash_handler' AND received_amount = NEW.received_amount;
      IF v_event_count = 0 THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Reconciliation requires immutable cash-handler receipt evidence';
      END IF;
    ELSEIF NEW.status = 'discrepancy' THEN
      SELECT COUNT(*) INTO v_submitted_count FROM cod_reconciliation_events
        WHERE batch_id = NEW.id AND event_type = 'batch_submitted' AND submission_slot = 1;
      SELECT allocated_amount INTO v_allocated FROM cod_remittance_batch_allocation_totals
        WHERE batch_id = NEW.id FOR UPDATE;
      IF v_submitted_count = 0 OR v_allocated <> NEW.declared_amount THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Discrepancy receipt cannot be finalized before complete allocation submission';
      END IF;
      SELECT COUNT(*) INTO v_event_count FROM shipment_cod_discrepancy_cases
        WHERE batch_id = NEW.id AND scope = 'remittance_batch' AND status = 'open'
          AND expected_amount = NEW.declared_amount AND actual_amount = NEW.received_amount;
      IF NEW.received_amount IS NULL OR NEW.received_amount = NEW.declared_amount OR v_event_count = 0 THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Receipt variance requires an open matching discrepancy case';
      END IF;
      SELECT COUNT(*) INTO v_event_count FROM cod_reconciliation_events
        WHERE batch_id = NEW.id AND event_type = 'cash_received' AND receipt_slot = 1
          AND actor_capability = 'cash_handler' AND received_amount = NEW.received_amount;
      IF v_event_count = 0 THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Batch discrepancy requires immutable cash-handler receipt evidence';
      END IF;
    ELSEIF NEW.status = 'reconciled' THEN
      SELECT COUNT(*) INTO v_event_count FROM cod_reconciliation_events
        WHERE batch_id = NEW.id AND event_type = 'batch_reconciled' AND finalized_slot = 1
          AND actor_user_id = NEW.reviewed_by AND occurred_at = NEW.reviewed_at
          AND expected_amount = NEW.declared_amount AND received_amount = NEW.received_amount;
      SELECT allocated_amount INTO v_allocated FROM cod_remittance_batch_allocation_totals WHERE batch_id = NEW.id FOR UPDATE;
      SELECT COUNT(*) INTO v_open_discrepancies FROM shipment_cod_discrepancy_cases d
        WHERE d.status = 'open' AND (d.batch_id = NEW.id OR d.collection_event_id IN (
          SELECT a.collection_event_id FROM cod_remittance_allocations a WHERE a.batch_id = NEW.id));
      IF v_event_count = 0 OR NEW.received_amount IS NULL OR NEW.received_amount <> NEW.declared_amount
        OR v_allocated <> NEW.declared_amount OR v_open_discrepancies > 0 THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Remittance cannot reconcile with incomplete allocations, receipt mismatch, or open discrepancy';
      END IF;
    ELSEIF NEW.status = 'void' THEN
      SELECT COUNT(*) INTO v_event_count FROM cod_reconciliation_events
        WHERE batch_id = NEW.id AND event_type = 'batch_voided' AND finalized_slot = 1
          AND actor_user_id = NEW.reviewed_by AND occurred_at = NEW.reviewed_at;
      IF v_event_count = 0 OR OLD.status = 'reconciled' OR NEW.received_amount IS NOT NULL THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Only an unreceived, unreconciled batch can be voided with an audit event';
      END IF;
    ELSE
      SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Unsupported remittance status transition';
    END IF;
  END IF;

  IF NEW.status = 'void' AND OLD.status <> 'void' THEN
    UPDATE cod_remittance_collection_allocation_totals t
      JOIN (SELECT collection_event_id, SUM(amount_allocated) AS batch_event_total
        FROM cod_remittance_allocations WHERE batch_id = OLD.id GROUP BY collection_event_id) a
      ON a.collection_event_id = t.collection_event_id
      SET t.allocated_amount = t.allocated_amount - a.batch_event_total;
    UPDATE cod_remittance_batch_allocation_totals
      SET allocated_amount = allocated_amount - COALESCE((
        SELECT SUM(amount_allocated) FROM cod_remittance_allocations WHERE batch_id = OLD.id), 0.00)
      WHERE batch_id = OLD.id;
  END IF;
END//

-- Immutable reconciliation events are the transition authority. The declared
-- amount must be fully allocated before submission; partial remittance remains
-- possible because a batch may declare less than the driver's total collections.
CREATE TRIGGER trg_cre_integrity_before_insert BEFORE INSERT ON cod_reconciliation_events
FOR EACH ROW
BEGIN
  DECLARE v_declared DECIMAL(10,2) DEFAULT NULL;
  DECLARE v_status VARCHAR(32) DEFAULT NULL;
  DECLARE v_received DECIMAL(10,2) DEFAULT NULL;
  DECLARE v_driver_user_id INT UNSIGNED DEFAULT NULL;
  DECLARE v_submitter_user_id INT UNSIGNED DEFAULT NULL;
  DECLARE v_submitter_capability VARCHAR(32) DEFAULT NULL;
  DECLARE v_allocated DECIMAL(12,2) DEFAULT 0.00;
  DECLARE v_open_discrepancies INT DEFAULT 0;
  DECLARE v_user_role VARCHAR(32) DEFAULT NULL;
  DECLARE v_submission_event_id BIGINT UNSIGNED DEFAULT NULL;
  DECLARE v_receipt_event_id BIGINT UNSIGNED DEFAULT NULL;

  SELECT declared_amount, status, received_amount, driver_user_id, submitted_by_user_id,
         submitted_by_capability
    INTO v_declared, v_status, v_received, v_driver_user_id, v_submitter_user_id,
         v_submitter_capability
    FROM cod_remittance_batches WHERE id = NEW.batch_id FOR UPDATE;
  IF v_declared IS NULL THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Remittance batch does not exist';
  END IF;

  IF NEW.event_type = 'batch_submitted' THEN
    IF NEW.submission_slot <> 1 OR NEW.receipt_slot IS NOT NULL OR v_status <> 'submitted'
      OR NEW.from_status IS NOT NULL OR NEW.to_status <> 'submitted'
      OR NEW.expected_amount <> v_declared OR NEW.received_amount IS NOT NULL OR NEW.variance_amount IS NOT NULL THEN
      SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Invalid remittance submission event';
    END IF;
    SELECT allocated_amount INTO v_allocated FROM cod_remittance_batch_allocation_totals
      WHERE batch_id = NEW.batch_id FOR UPDATE;
    IF v_allocated <> v_declared THEN
      SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Remittance cannot be submitted until allocations equal the declared amount';
    END IF;
    IF NEW.actor_user_id <> v_submitter_user_id OR NEW.actor_capability IS NULL
      OR NEW.actor_capability NOT IN ('delivery_driver','cash_handler')
      OR (NEW.actor_capability = 'delivery_driver' AND
        (NEW.actor_user_id <> v_driver_user_id OR v_submitter_capability IS NOT NULL))
      OR (NEW.actor_capability = 'cash_handler' AND
        (v_submitter_capability IS NULL OR v_submitter_capability <> 'cash_handler')) THEN
      SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Submission actor does not match the recorded driver or cash handler';
    END IF;
    INSERT IGNORE INTO cod_remittance_batch_event_state (batch_id) VALUES (NEW.batch_id);
    SELECT batch_submitted_event_id INTO v_submission_event_id FROM cod_remittance_batch_event_state
      WHERE batch_id = NEW.batch_id FOR UPDATE;
    IF v_submission_event_id IS NOT NULL THEN
      SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Remittance batch already has a submission event';
    END IF;
  ELSEIF NEW.event_type = 'cash_received' THEN
    IF NEW.submission_slot IS NOT NULL OR NEW.receipt_slot <> 1 OR v_status <> 'submitted'
      OR NEW.actor_capability <> 'cash_handler' OR NEW.expected_amount <> v_declared
      OR NEW.received_amount IS NULL OR NEW.variance_amount <> NEW.received_amount - NEW.expected_amount
      OR NEW.from_status <> 'submitted'
      OR (NEW.received_amount = v_declared AND NEW.to_status <> 'reconciliation_pending')
      OR (NEW.received_amount <> v_declared AND NEW.to_status <> 'discrepancy') THEN
      SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Cash receipt must be separately confirmed by an assigned cash handler';
    END IF;
    INSERT IGNORE INTO cod_remittance_batch_event_state (batch_id) VALUES (NEW.batch_id);
    SELECT batch_submitted_event_id, cash_received_event_id
      INTO v_submission_event_id, v_receipt_event_id FROM cod_remittance_batch_event_state
      WHERE batch_id = NEW.batch_id FOR UPDATE;
    SELECT allocated_amount INTO v_allocated FROM cod_remittance_batch_allocation_totals
      WHERE batch_id = NEW.batch_id FOR UPDATE;
    IF v_submission_event_id IS NULL OR v_receipt_event_id IS NOT NULL OR v_allocated <> v_declared THEN
      SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Cash receipt requires a submitted batch fully allocated to its declaration';
    END IF;
  ELSEIF NEW.event_type = 'batch_reconciled' THEN
    SELECT role INTO v_user_role FROM users WHERE id = NEW.actor_user_id;
    SELECT allocated_amount INTO v_allocated FROM cod_remittance_batch_allocation_totals
      WHERE batch_id = NEW.batch_id FOR UPDATE;
    SELECT COUNT(*) INTO v_open_discrepancies FROM shipment_cod_discrepancy_cases d
      WHERE d.status = 'open' AND (d.batch_id = NEW.batch_id OR d.collection_event_id IN (
        SELECT a.collection_event_id FROM cod_remittance_allocations a WHERE a.batch_id = NEW.batch_id));
    IF NEW.finalized_slot <> 1 OR NEW.submission_slot IS NOT NULL OR NEW.receipt_slot IS NOT NULL
      OR v_status <> 'reconciliation_pending' OR v_user_role <> 'admin'
      OR NEW.actor_role_snapshot <> 'admin' OR NEW.from_status <> 'reconciliation_pending'
      OR NEW.to_status <> 'reconciled' OR NEW.expected_amount <> v_declared
      OR NEW.received_amount <> v_declared OR NEW.variance_amount <> 0
      OR v_received <> v_declared OR v_allocated <> v_declared OR v_open_discrepancies > 0 THEN
      SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Remittance reconciliation requires exact allocations, matching receipt, and no open discrepancy';
    END IF;
  ELSEIF NEW.event_type = 'batch_voided' THEN
    SELECT role INTO v_user_role FROM users WHERE id = NEW.actor_user_id;
    SELECT COUNT(*) INTO v_open_discrepancies FROM shipment_cod_discrepancy_cases d
      WHERE d.status = 'open' AND (d.batch_id = NEW.batch_id OR d.collection_event_id IN (
        SELECT a.collection_event_id FROM cod_remittance_allocations a WHERE a.batch_id = NEW.batch_id));
    IF NEW.finalized_slot <> 1 OR NEW.submission_slot IS NOT NULL OR NEW.receipt_slot IS NOT NULL
      OR v_status IN ('reconciled','void') OR v_received IS NOT NULL OR v_user_role <> 'admin'
      OR NEW.actor_role_snapshot <> 'admin' OR NEW.from_status <> v_status OR NEW.to_status <> 'void'
      OR v_open_discrepancies > 0 THEN
      SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Only an unreceived batch without open discrepancies may be voided by an administrator';
    END IF;
  ELSE
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Unsupported remittance reconciliation event';
  END IF;
END//

-- Preserve discrepancy evidence. A resolution event must precede the mutable
-- case closure and must retain the original expected/actual amounts.
CREATE TRIGGER trg_scde_resolution_before_insert BEFORE INSERT ON shipment_cod_discrepancy_events
FOR EACH ROW
BEGIN
  DECLARE v_role VARCHAR(32) DEFAULT NULL;
  DECLARE v_status VARCHAR(16) DEFAULT NULL;
  DECLARE v_expected DECIMAL(10,2) DEFAULT NULL;
  DECLARE v_actual DECIMAL(10,2) DEFAULT NULL;
  SELECT role INTO v_role FROM users WHERE id = NEW.actor_user_id;
  SELECT status, expected_amount, actual_amount INTO v_status, v_expected, v_actual
    FROM shipment_cod_discrepancy_cases WHERE id = NEW.discrepancy_case_id FOR UPDATE;
  IF NEW.event_type = 'resolved' AND (v_role <> 'admin' OR NEW.actor_role_snapshot <> 'admin'
    OR v_status <> 'open' OR NEW.from_status <> 'open' OR NEW.to_status <> 'resolved'
    OR NEW.expected_amount <> v_expected OR NEW.actual_amount <> v_actual) THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Discrepancy resolution requires an administrator and preserves original evidence';
  END IF;
END//

CREATE TRIGGER trg_scdc_resolution_before_update BEFORE UPDATE ON shipment_cod_discrepancy_cases
FOR EACH ROW
BEGIN
  DECLARE v_event_count INT DEFAULT 0;
  IF NEW.expected_amount <> OLD.expected_amount OR NEW.actual_amount <> OLD.actual_amount
    OR NEW.variance_amount <> OLD.variance_amount OR NEW.opened_by <> OLD.opened_by OR NEW.opened_at <> OLD.opened_at
    OR NEW.scope <> OLD.scope OR NOT (NEW.batch_id <=> OLD.batch_id)
    OR NOT (NEW.collection_event_id <=> OLD.collection_event_id)
    OR NOT (NEW.shipment_id <=> OLD.shipment_id) THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Original discrepancy evidence is immutable';
  END IF;
  IF OLD.status = 'resolved' AND (NEW.resolved_by <> OLD.resolved_by
    OR NEW.resolved_at <> OLD.resolved_at OR NEW.resolution_reason <> OLD.resolution_reason
    OR NEW.active_slot <> OLD.active_slot) THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Discrepancy resolution evidence is immutable';
  END IF;
  IF OLD.status = 'open' AND NEW.status = 'resolved' THEN
    SELECT COUNT(*) INTO v_event_count FROM shipment_cod_discrepancy_events e
      WHERE e.discrepancy_case_id = OLD.id AND e.event_type = 'resolved'
        AND e.from_status = 'open' AND e.to_status = 'resolved'
        AND e.actor_user_id = NEW.resolved_by AND e.reason = NEW.resolution_reason
        AND e.expected_amount = OLD.expected_amount AND e.actual_amount = OLD.actual_amount
        AND e.occurred_at = NEW.resolved_at;
    IF v_event_count = 0 OR NEW.resolved_by IS NULL OR NEW.resolved_at IS NULL OR NEW.resolution_reason IS NULL THEN
      SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Discrepancy resolution requires matching immutable actor, time, and reason evidence';
    END IF;
  ELSEIF NEW.status <> OLD.status THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Unsupported discrepancy state transition';
  END IF;
END//

DELIMITER ;

-- Cash receipt evidence is one immutable event per batch. Legacy events retain
-- NULL slots/capabilities and are not rewritten by this migration.

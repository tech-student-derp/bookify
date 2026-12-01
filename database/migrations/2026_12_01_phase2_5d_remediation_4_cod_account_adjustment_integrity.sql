-- Bookify Phase 2.5D Remediation Batch 4: COD account and adjustment integrity.
-- Apply once after Phase 2.5D.1-.4 and Batches 1-3.
-- MariaDB 10.4.32 / InnoDB. One-time additive migration; preserves historical records.

-- Derived ledger totals and adjustment event-state tables avoid MariaDB Error 1442
-- (triggers querying their own target table) and provide current-read FOR UPDATE
-- locks under REPEATABLE READ.
CREATE TABLE shipment_cod_account_ledger_totals (
  shipment_id BIGINT UNSIGNED NOT NULL,
  approved_additional_due_total DECIMAL(12,2) NOT NULL DEFAULT 0.00,
  approved_reduce_due_total DECIMAL(12,2) NOT NULL DEFAULT 0.00,
  approved_write_off_total DECIMAL(12,2) NOT NULL DEFAULT 0.00,
  collected_total DECIMAL(12,2) NOT NULL DEFAULT 0.00,
  refunded_total DECIMAL(12,2) NOT NULL DEFAULT 0.00,
  updated_at DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP ON UPDATE CURRENT_TIMESTAMP,
  PRIMARY KEY (shipment_id),
  CONSTRAINT chk_scalt_amounts CHECK (
    approved_additional_due_total >= 0
    AND approved_reduce_due_total >= 0
    AND approved_write_off_total >= 0
    AND collected_total >= 0
    AND refunded_total >= 0
  ),
  CONSTRAINT fk_scalt_account FOREIGN KEY (shipment_id)
    REFERENCES shipment_cod_accounts (shipment_id) ON DELETE RESTRICT ON UPDATE RESTRICT
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

CREATE TABLE shipment_cod_adjustment_event_state (
  adjustment_id BIGINT UNSIGNED NOT NULL,
  requested_event_id BIGINT UNSIGNED NULL,
  approved_event_id BIGINT UNSIGNED NULL,
  rejected_event_id BIGINT UNSIGNED NULL,
  updated_at DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP ON UPDATE CURRENT_TIMESTAMP,
  PRIMARY KEY (adjustment_id),
  UNIQUE KEY uq_scaes_requested (requested_event_id),
  UNIQUE KEY uq_scaes_approved (approved_event_id),
  UNIQUE KEY uq_scaes_rejected (rejected_event_id),
  CONSTRAINT fk_scaes_adjustment FOREIGN KEY (adjustment_id)
    REFERENCES shipment_cod_adjustments (id) ON DELETE RESTRICT ON UPDATE RESTRICT
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

-- One-time initialization from existing committed ledger rows.
INSERT INTO shipment_cod_account_ledger_totals (
  shipment_id, approved_additional_due_total, approved_reduce_due_total,
  approved_write_off_total, collected_total, refunded_total
)
SELECT
  a.shipment_id,
  COALESCE(adj.add_due, 0.00),
  COALESCE(adj.red_due, 0.00),
  COALESCE(adj.write_off, 0.00),
  COALESCE(col.col_sum, 0.00),
  COALESCE(ref.ref_sum, 0.00)
FROM shipment_cod_accounts a
LEFT JOIN (
  SELECT
    shipment_id,
    SUM(CASE WHEN status = 'approved' AND adjustment_type = 'additional_due' THEN amount ELSE 0.00 END) AS add_due,
    SUM(CASE WHEN status = 'approved' AND adjustment_type = 'reduce_due' THEN amount ELSE 0.00 END) AS red_due,
    SUM(CASE WHEN status = 'approved' AND adjustment_type = 'write_off' THEN amount ELSE 0.00 END) AS write_off
  FROM shipment_cod_adjustments
  GROUP BY shipment_id
) adj ON adj.shipment_id = a.shipment_id
LEFT JOIN (
  SELECT shipment_id, SUM(amount_collected) AS col_sum
  FROM shipment_cod_collection_events
  GROUP BY shipment_id
) col ON col.shipment_id = a.shipment_id
LEFT JOIN (
  SELECT shipment_id, SUM(amount_refunded) AS ref_sum
  FROM shipment_cod_refund_events
  GROUP BY shipment_id
) ref ON ref.shipment_id = a.shipment_id;

INSERT INTO shipment_cod_adjustment_event_state (
  adjustment_id, requested_event_id, approved_event_id, rejected_event_id
)
SELECT
  adj.id,
  ev.req_id,
  ev.app_id,
  ev.rej_id
FROM shipment_cod_adjustments adj
LEFT JOIN (
  SELECT
    adjustment_id,
    MIN(CASE WHEN event_type = 'requested' THEN id END) AS req_id,
    MIN(CASE WHEN event_type = 'approved' THEN id END) AS app_id,
    MIN(CASE WHEN event_type = 'rejected' THEN id END) AS rej_id
  FROM shipment_cod_adjustment_events
  GROUP BY adjustment_id
) ev ON ev.adjustment_id = adj.id;

DELIMITER //

-- Keep derived account ledger totals synchronized with immutable collection and refund events.
CREATE TRIGGER trg_scce_ledger_after_insert
AFTER INSERT ON shipment_cod_collection_events
FOR EACH ROW
BEGIN
  INSERT IGNORE INTO shipment_cod_account_ledger_totals (shipment_id) VALUES (NEW.shipment_id);
  UPDATE shipment_cod_account_ledger_totals
    SET collected_total = collected_total + NEW.amount_collected
    WHERE shipment_id = NEW.shipment_id;
END//

CREATE TRIGGER trg_scre_account_ledger_after_insert
AFTER INSERT ON shipment_cod_refund_events
FOR EACH ROW FOLLOWS trg_scre_totals_after_insert
BEGIN
  INSERT IGNORE INTO shipment_cod_account_ledger_totals (shipment_id) VALUES (NEW.shipment_id);
  UPDATE shipment_cod_account_ledger_totals
    SET refunded_total = refunded_total + NEW.amount_refunded
    WHERE shipment_id = NEW.shipment_id;
END//

-- COD account creation, state transitions, balance consistency, and closure guards.
CREATE TRIGGER trg_scoda_integrity_before_insert
BEFORE INSERT ON shipment_cod_accounts
FOR EACH ROW
BEGIN
  DECLARE v_order_id BIGINT UNSIGNED DEFAULT NULL;
  DECLARE v_ship_model VARCHAR(32) DEFAULT NULL;
  DECLARE v_ship_status VARCHAR(32) DEFAULT NULL;
  DECLARE v_pay_method VARCHAR(32) DEFAULT NULL;

  SELECT s.order_id, s.fulfillment_model_snapshot, s.status, o.payment_method
    INTO v_order_id, v_ship_model, v_ship_status, v_pay_method
    FROM order_shipments s
    JOIN orders o ON o.id = s.order_id
    WHERE s.id = NEW.shipment_id
    FOR UPDATE;
  IF v_order_id IS NULL OR v_ship_model <> 'shipment_v1' OR v_pay_method <> 'cash_on_delivery' THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'COD account requires a shipment_v1 cash_on_delivery shipment';
  END IF;
  IF v_ship_status IN ('cancelled','returned_to_origin') THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Cannot open a new COD account for a cancelled or returned shipment';
  END IF;
  IF NEW.current_expected_amount <> NEW.initial_expected_amount THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'New COD account current expected amount must equal initial expected amount';
  END IF;
  IF (NEW.initial_expected_amount = 0.00 AND NEW.status <> 'not_due')
    OR (NEW.initial_expected_amount > 0.00 AND NEW.status <> 'awaiting_collection') THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Invalid initial COD account status for expected amount';
  END IF;
END//

CREATE TRIGGER trg_scoda_ledger_after_insert
AFTER INSERT ON shipment_cod_accounts
FOR EACH ROW
BEGIN
  INSERT IGNORE INTO shipment_cod_account_ledger_totals (shipment_id) VALUES (NEW.shipment_id);
END//

CREATE TRIGGER trg_scoda_integrity_before_update
BEFORE UPDATE ON shipment_cod_accounts
FOR EACH ROW
BEGIN
  DECLARE v_add_due DECIMAL(12,2) DEFAULT 0.00;
  DECLARE v_red_due DECIMAL(12,2) DEFAULT 0.00;
  DECLARE v_write_off DECIMAL(12,2) DEFAULT 0.00;
  DECLARE v_collected DECIMAL(12,2) DEFAULT 0.00;
  DECLARE v_refunded DECIMAL(12,2) DEFAULT 0.00;
  DECLARE v_expected_due DECIMAL(12,2) DEFAULT 0.00;
  DECLARE v_ship_status VARCHAR(32) DEFAULT NULL;
  DECLARE v_unremitted_count INT DEFAULT 0;
  DECLARE v_open_batches INT DEFAULT 0;
  DECLARE v_open_discrepancies INT DEFAULT 0;
  DECLARE v_open_refunds INT DEFAULT 0;

  IF NEW.shipment_id <> OLD.shipment_id OR NEW.initial_expected_amount <> OLD.initial_expected_amount THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'COD account shipment and initial expected amount are immutable';
  END IF;

  IF OLD.status IN ('cancelled','not_due') AND NEW.status <> OLD.status THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Terminal COD account status cannot be reopened';
  END IF;

  INSERT IGNORE INTO shipment_cod_account_ledger_totals (shipment_id) VALUES (NEW.shipment_id);
  SELECT approved_additional_due_total, approved_reduce_due_total, approved_write_off_total,
         collected_total, refunded_total
    INTO v_add_due, v_red_due, v_write_off, v_collected, v_refunded
    FROM shipment_cod_account_ledger_totals
    WHERE shipment_id = NEW.shipment_id FOR UPDATE;

  SET v_expected_due = OLD.initial_expected_amount + v_add_due - v_red_due - v_write_off;
  IF NEW.current_expected_amount <> v_expected_due THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'COD account current expected amount must match initial amount and approved adjustments';
  END IF;

  IF NEW.status <> OLD.status THEN
    IF NEW.status = 'awaiting_collection' THEN
      IF OLD.status IN ('reconciled','cancelled','not_due') OR v_collected > 0.00 THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Cannot transition COD account back to awaiting_collection';
      END IF;

    ELSEIF NEW.status = 'partially_collected' THEN
      IF v_collected <= 0.00 OR (v_collected - v_refunded) >= NEW.current_expected_amount THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Partially collected status requires positive retained cash below current due';
      END IF;

    ELSEIF NEW.status IN ('collected_pending_remittance','remitted_pending_reconciliation') THEN
      IF v_collected <= 0.00 OR (v_collected - v_refunded) < NEW.current_expected_amount THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Collected COD account status requires retained cash covering current due';
      END IF;

    ELSEIF NEW.status = 'refund_pending' THEN
      SELECT COUNT(*) INTO v_open_refunds
        FROM shipment_cod_refund_requests
        WHERE shipment_id = NEW.shipment_id AND status IN ('pending_approval','approved_pending_issue','partially_issued');
      IF v_open_refunds = 0 THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'COD account refund_pending requires an active refund obligation';
      END IF;

    ELSEIF NEW.status = 'discrepancy' THEN
      SELECT COUNT(*) INTO v_open_discrepancies
        FROM shipment_cod_discrepancy_cases d
        WHERE d.status = 'open' AND (
          d.shipment_id = NEW.shipment_id
          OR d.batch_id IN (SELECT a.batch_id FROM cod_remittance_allocations a WHERE a.shipment_id = NEW.shipment_id)
        );
      IF v_open_discrepancies = 0 THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'COD account discrepancy status requires an open discrepancy case';
      END IF;

    ELSEIF NEW.status = 'reconciled' THEN
      SELECT COUNT(*) INTO v_unremitted_count
        FROM shipment_cod_collection_events c
        LEFT JOIN cod_remittance_collection_allocation_totals t ON t.collection_event_id = c.id
        WHERE c.shipment_id = NEW.shipment_id AND c.amount_collected > COALESCE(t.allocated_amount, 0.00);
      SELECT COUNT(*) INTO v_open_batches
        FROM cod_remittance_allocations a
        JOIN cod_remittance_batches b ON b.id = a.batch_id
        WHERE a.shipment_id = NEW.shipment_id AND b.status NOT IN ('reconciled','void');
      SELECT COUNT(*) INTO v_open_discrepancies
        FROM shipment_cod_discrepancy_cases d
        WHERE d.status = 'open' AND (
          d.shipment_id = NEW.shipment_id
          OR d.batch_id IN (SELECT a.batch_id FROM cod_remittance_allocations a WHERE a.shipment_id = NEW.shipment_id)
        );
      SELECT COUNT(*) INTO v_open_refunds
        FROM shipment_cod_refund_requests rr
        LEFT JOIN shipment_cod_refund_request_totals rrt ON rrt.refund_request_id = rr.id
        WHERE rr.shipment_id = NEW.shipment_id
          AND (rr.status IN ('pending_approval','approved_pending_issue','partially_issued')
            OR (rr.amount_approved IS NOT NULL AND rr.amount_approved > COALESCE(rrt.issued_total, 0.00)));
      IF (v_collected - v_refunded) <> NEW.current_expected_amount
        OR v_unremitted_count > 0 OR v_open_batches > 0
        OR v_open_discrepancies > 0 OR v_open_refunds > 0 THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'COD account cannot reconcile with unsettled cash, remittance, discrepancy, or refund obligations';
      END IF;

    ELSEIF NEW.status IN ('cancelled','not_due') THEN
      SELECT status INTO v_ship_status FROM order_shipments WHERE id = NEW.shipment_id FOR UPDATE;
      SELECT COUNT(*) INTO v_open_batches
        FROM cod_remittance_allocations a
        JOIN cod_remittance_batches b ON b.id = a.batch_id
        WHERE a.shipment_id = NEW.shipment_id AND b.status NOT IN ('reconciled','void');
      SELECT COUNT(*) INTO v_open_discrepancies
        FROM shipment_cod_discrepancy_cases d
        WHERE d.status = 'open' AND (
          d.shipment_id = NEW.shipment_id
          OR d.batch_id IN (SELECT a.batch_id FROM cod_remittance_allocations a WHERE a.shipment_id = NEW.shipment_id)
        );
      SELECT COUNT(*) INTO v_open_refunds
        FROM shipment_cod_refund_requests rr
        LEFT JOIN shipment_cod_refund_request_totals rrt ON rrt.refund_request_id = rr.id
        WHERE rr.shipment_id = NEW.shipment_id
          AND (rr.status IN ('pending_approval','approved_pending_issue','partially_issued')
            OR (rr.amount_approved IS NOT NULL AND rr.amount_approved > COALESCE(rrt.issued_total, 0.00)));
      IF NEW.current_expected_amount <> 0.00 OR (v_collected - v_refunded) <> 0.00
        OR v_open_batches > 0 OR v_open_discrepancies > 0 OR v_open_refunds > 0
        OR (NEW.status = 'cancelled' AND v_ship_status NOT IN ('cancelled','returned_to_origin')) THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'COD account cannot close with outstanding balance, remittance, discrepancy, refund, or active shipment';
      END IF;

    ELSE
      SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Unsupported COD account status transition';
    END IF;
  END IF;
END//

CREATE TRIGGER trg_scoda_no_delete
BEFORE DELETE ON shipment_cod_accounts
FOR EACH ROW
BEGIN
  SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'COD accounts cannot be deleted';
END//

-- Adjustment creation, event-backed approval/rejection, and balance protection.
CREATE TRIGGER trg_scodadj_integrity_before_insert
BEFORE INSERT ON shipment_cod_adjustments
FOR EACH ROW
BEGIN
  DECLARE v_acct_status VARCHAR(32) DEFAULT NULL;
  DECLARE v_initial_due DECIMAL(10,2) DEFAULT NULL;
  DECLARE v_current_due DECIMAL(10,2) DEFAULT NULL;
  DECLARE v_collected DECIMAL(12,2) DEFAULT 0.00;
  DECLARE v_refunded DECIMAL(12,2) DEFAULT 0.00;
  DECLARE v_creator_status VARCHAR(32) DEFAULT NULL;
  DECLARE v_event_status VARCHAR(32) DEFAULT NULL;
  DECLARE v_event_actor INT UNSIGNED DEFAULT NULL;

  SELECT status, initial_expected_amount, current_expected_amount
    INTO v_acct_status, v_initial_due, v_current_due
    FROM shipment_cod_accounts WHERE shipment_id = NEW.shipment_id FOR UPDATE;
  IF v_acct_status IS NULL OR v_acct_status IN ('cancelled','not_due') THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'COD adjustment requires an active COD account';
  END IF;

  SELECT account_status INTO v_creator_status FROM users WHERE id = NEW.created_by;
  IF v_creator_status IS NULL OR v_creator_status <> 'active' THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'COD adjustment creator must be an active user';
  END IF;

  INSERT IGNORE INTO shipment_cod_account_ledger_totals (shipment_id) VALUES (NEW.shipment_id);
  SELECT collected_total, refunded_total INTO v_collected, v_refunded
    FROM shipment_cod_account_ledger_totals WHERE shipment_id = NEW.shipment_id FOR UPDATE;

  IF NEW.approval_mode = 'authorized_user' THEN
    IF NEW.status <> 'pending_approval' THEN
      SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Authorized COD adjustments must begin pending approval';
    END IF;
  ELSEIF NEW.approval_mode = 'automatic_order_rule' THEN
    IF v_collected > 0.00 THEN
      SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Automatic seller-decline adjustment is prohibited after collection';
    END IF;
    SELECT to_fulfillment_status, actor_user_id
      INTO v_event_status, v_event_actor
      FROM order_item_fulfillment_events
      WHERE id = NEW.source_fulfillment_event_id AND order_item_id = NEW.order_item_id AND shipment_id = NEW.shipment_id;
    IF v_event_status IS NULL OR v_event_status <> 'declined' OR v_event_actor <> NEW.created_by THEN
      SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Automatic COD adjustment must reference a seller decline event by the same actor';
    END IF;
  END IF;

  IF NEW.adjustment_type IN ('reduce_due','write_off') AND (v_current_due - NEW.amount) < 0.00 THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'COD adjustment exceeds current expected COD due';
  END IF;
  IF NEW.adjustment_type = 'write_off' AND (v_current_due - NEW.amount) < GREATEST(v_collected - v_refunded, 0.00) THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'COD write-off cannot reduce due below retained unrefunded cash';
  END IF;
END//

CREATE TRIGGER trg_scodadj_totals_after_insert
AFTER INSERT ON shipment_cod_adjustments
FOR EACH ROW
BEGIN
  INSERT IGNORE INTO shipment_cod_adjustment_event_state (adjustment_id) VALUES (NEW.id);
  IF NEW.status = 'approved' THEN
    IF NEW.adjustment_type = 'additional_due' THEN
      UPDATE shipment_cod_account_ledger_totals
        SET approved_additional_due_total = approved_additional_due_total + NEW.amount
        WHERE shipment_id = NEW.shipment_id;
    ELSEIF NEW.adjustment_type = 'reduce_due' THEN
      UPDATE shipment_cod_account_ledger_totals
        SET approved_reduce_due_total = approved_reduce_due_total + NEW.amount
        WHERE shipment_id = NEW.shipment_id;
    ELSEIF NEW.adjustment_type = 'write_off' THEN
      UPDATE shipment_cod_account_ledger_totals
        SET approved_write_off_total = approved_write_off_total + NEW.amount
        WHERE shipment_id = NEW.shipment_id;
    END IF;
  END IF;
END//

CREATE TRIGGER trg_scodadje_integrity_before_insert
BEFORE INSERT ON shipment_cod_adjustment_events
FOR EACH ROW
BEGIN
  DECLARE v_adj_status VARCHAR(32) DEFAULT NULL;
  DECLARE v_adj_mode VARCHAR(32) DEFAULT NULL;
  DECLARE v_adj_creator INT UNSIGNED DEFAULT NULL;
  DECLARE v_req_id BIGINT UNSIGNED DEFAULT NULL;
  DECLARE v_app_id BIGINT UNSIGNED DEFAULT NULL;
  DECLARE v_rej_id BIGINT UNSIGNED DEFAULT NULL;
  DECLARE v_actor_role VARCHAR(32) DEFAULT NULL;

  SELECT status, approval_mode, created_by
    INTO v_adj_status, v_adj_mode, v_adj_creator
    FROM shipment_cod_adjustments
    WHERE id = NEW.adjustment_id AND shipment_id = NEW.shipment_id FOR UPDATE;
  IF v_adj_status IS NULL THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'COD adjustment does not exist for this shipment';
  END IF;

  INSERT IGNORE INTO shipment_cod_adjustment_event_state (adjustment_id) VALUES (NEW.adjustment_id);
  SELECT requested_event_id, approved_event_id, rejected_event_id
    INTO v_req_id, v_app_id, v_rej_id
    FROM shipment_cod_adjustment_event_state
    WHERE adjustment_id = NEW.adjustment_id FOR UPDATE;

  IF NEW.actor_user_id IS NOT NULL THEN
    SELECT role INTO v_actor_role FROM users WHERE id = NEW.actor_user_id;
    IF v_actor_role IS NULL THEN
      SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'COD adjustment event actor does not exist';
    END IF;
  END IF;

  IF NEW.event_type = 'requested' THEN
    IF NEW.from_status IS NOT NULL OR NEW.to_status <> 'pending_approval'
      OR v_adj_status <> 'pending_approval' OR v_req_id IS NOT NULL
      OR NEW.actor_user_id IS NULL OR NEW.actor_user_id <> v_adj_creator THEN
      SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Invalid COD adjustment requested event';
    END IF;
  ELSEIF NEW.event_type = 'approved' THEN
    IF v_app_id IS NOT NULL OR v_rej_id IS NOT NULL OR NEW.to_status <> 'approved' THEN
      SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'COD adjustment already has a decision event';
    END IF;
    IF v_adj_mode = 'automatic_order_rule' THEN
      IF NEW.actor_user_id IS NOT NULL OR NEW.actor_role_snapshot <> 'system'
        OR v_adj_status <> 'approved' THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Automatic COD adjustment approval event must use system actor';
      END IF;
    ELSE
      IF NEW.actor_user_id IS NULL OR v_actor_role <> 'admin' OR NEW.actor_role_snapshot <> 'admin'
        OR NEW.from_status <> 'pending_approval' OR v_adj_status <> 'pending_approval' THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'COD adjustment approval requires an authorized administrator';
      END IF;
    END IF;
  ELSEIF NEW.event_type = 'rejected' THEN
    IF v_app_id IS NOT NULL OR v_rej_id IS NOT NULL OR NEW.from_status <> 'pending_approval'
      OR NEW.to_status <> 'rejected' OR v_adj_status <> 'pending_approval'
      OR NEW.actor_user_id IS NULL OR v_actor_role <> 'admin' OR NEW.actor_role_snapshot <> 'admin' THEN
      SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'COD adjustment rejection requires an authorized administrator';
    END IF;
  ELSE
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Unsupported COD adjustment event type';
  END IF;
END//

CREATE TRIGGER trg_scodadje_event_state_after_insert
AFTER INSERT ON shipment_cod_adjustment_events
FOR EACH ROW
BEGIN
  INSERT IGNORE INTO shipment_cod_adjustment_event_state (adjustment_id) VALUES (NEW.adjustment_id);
  IF NEW.event_type = 'requested' THEN
    UPDATE shipment_cod_adjustment_event_state SET requested_event_id = NEW.id WHERE adjustment_id = NEW.adjustment_id;
  ELSEIF NEW.event_type = 'approved' THEN
    UPDATE shipment_cod_adjustment_event_state SET approved_event_id = NEW.id WHERE adjustment_id = NEW.adjustment_id;
  ELSEIF NEW.event_type = 'rejected' THEN
    UPDATE shipment_cod_adjustment_event_state SET rejected_event_id = NEW.id WHERE adjustment_id = NEW.adjustment_id;
  END IF;
END//

CREATE TRIGGER trg_scodadj_integrity_before_update
BEFORE UPDATE ON shipment_cod_adjustments
FOR EACH ROW FOLLOWS trg_scodadj_source_before_update
BEGIN
  DECLARE v_acct_status VARCHAR(32) DEFAULT NULL;
  DECLARE v_initial_due DECIMAL(10,2) DEFAULT NULL;
  DECLARE v_add_due DECIMAL(12,2) DEFAULT 0.00;
  DECLARE v_red_due DECIMAL(12,2) DEFAULT 0.00;
  DECLARE v_write_off DECIMAL(12,2) DEFAULT 0.00;
  DECLARE v_collected DECIMAL(12,2) DEFAULT 0.00;
  DECLARE v_refunded DECIMAL(12,2) DEFAULT 0.00;
  DECLARE v_current_due DECIMAL(12,2) DEFAULT 0.00;
  DECLARE v_approver_role VARCHAR(32) DEFAULT NULL;
  DECLARE v_app_id BIGINT UNSIGNED DEFAULT NULL;
  DECLARE v_rej_id BIGINT UNSIGNED DEFAULT NULL;
  DECLARE v_ev_count INT DEFAULT 0;

  IF NEW.shipment_id <> OLD.shipment_id
    OR NOT (NEW.order_item_id <=> OLD.order_item_id)
    OR NOT (NEW.source_fulfillment_event_id <=> OLD.source_fulfillment_event_id)
    OR NOT (NEW.source_destination_revision_fee_id <=> OLD.source_destination_revision_fee_id)
    OR NEW.adjustment_type <> OLD.adjustment_type
    OR NEW.amount <> OLD.amount
    OR NEW.reason <> OLD.reason
    OR NEW.request_key <> OLD.request_key
    OR NEW.approval_mode <> OLD.approval_mode
    OR NEW.created_by <> OLD.created_by
    OR NEW.created_at <> OLD.created_at THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'COD adjustment identity and requested values are immutable';
  END IF;

  IF OLD.status IN ('approved','rejected') THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Finalized COD adjustment cannot be modified';
  END IF;

  IF NEW.status <> OLD.status THEN
    SELECT approved_event_id, rejected_event_id INTO v_app_id, v_rej_id
      FROM shipment_cod_adjustment_event_state WHERE adjustment_id = NEW.id FOR UPDATE;
    SELECT role INTO v_approver_role FROM users WHERE id = NEW.approved_by;
    IF v_approver_role IS NULL OR v_approver_role <> 'admin' THEN
      SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'COD adjustment decision requires an authorized administrator';
    END IF;

    IF OLD.status = 'pending_approval' AND NEW.status = 'approved' THEN
      SELECT COUNT(*) INTO v_ev_count
        FROM shipment_cod_adjustment_events
        WHERE id = v_app_id AND adjustment_id = NEW.id AND shipment_id = NEW.shipment_id
          AND event_type = 'approved' AND from_status = 'pending_approval' AND to_status = 'approved'
          AND actor_user_id = NEW.approved_by AND actor_role_snapshot = 'admin'
          AND occurred_at = NEW.approved_at;
      IF v_ev_count = 0 THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'COD adjustment approval requires matching immutable approval event evidence';
      END IF;

      SELECT status, initial_expected_amount INTO v_acct_status, v_initial_due
        FROM shipment_cod_accounts WHERE shipment_id = NEW.shipment_id FOR UPDATE;
      IF v_acct_status IS NULL OR v_acct_status IN ('cancelled','not_due') THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Cannot approve COD adjustment for closed COD account';
      END IF;

      INSERT IGNORE INTO shipment_cod_account_ledger_totals (shipment_id) VALUES (NEW.shipment_id);
      SELECT approved_additional_due_total, approved_reduce_due_total, approved_write_off_total,
             collected_total, refunded_total
        INTO v_add_due, v_red_due, v_write_off, v_collected, v_refunded
        FROM shipment_cod_account_ledger_totals WHERE shipment_id = NEW.shipment_id FOR UPDATE;
      SET v_current_due = v_initial_due + v_add_due - v_red_due - v_write_off;

      IF NEW.adjustment_type IN ('reduce_due','write_off') AND (v_current_due - NEW.amount) < 0.00 THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'COD adjustment exceeds current expected COD due';
      END IF;
      IF NEW.adjustment_type = 'write_off' AND (v_current_due - NEW.amount) < GREATEST(v_collected - v_refunded, 0.00) THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'COD write-off cannot reduce due below retained unrefunded cash';
      END IF;

    ELSEIF OLD.status = 'pending_approval' AND NEW.status = 'rejected' THEN
      SELECT COUNT(*) INTO v_ev_count
        FROM shipment_cod_adjustment_events
        WHERE id = v_rej_id AND adjustment_id = NEW.id AND shipment_id = NEW.shipment_id
          AND event_type = 'rejected' AND from_status = 'pending_approval' AND to_status = 'rejected'
          AND actor_user_id = NEW.approved_by AND actor_role_snapshot = 'admin'
          AND occurred_at = NEW.rejected_at;
      IF v_ev_count = 0 THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'COD adjustment rejection requires matching immutable rejection event evidence';
      END IF;
    ELSE
      SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Unsupported COD adjustment status transition';
    END IF;
  END IF;
END//

CREATE TRIGGER trg_scodadj_totals_after_update
AFTER UPDATE ON shipment_cod_adjustments
FOR EACH ROW
BEGIN
  IF OLD.status = 'pending_approval' AND NEW.status = 'approved' THEN
    IF NEW.adjustment_type = 'additional_due' THEN
      UPDATE shipment_cod_account_ledger_totals
        SET approved_additional_due_total = approved_additional_due_total + NEW.amount
        WHERE shipment_id = NEW.shipment_id;
    ELSEIF NEW.adjustment_type = 'reduce_due' THEN
      UPDATE shipment_cod_account_ledger_totals
        SET approved_reduce_due_total = approved_reduce_due_total + NEW.amount
        WHERE shipment_id = NEW.shipment_id;
    ELSEIF NEW.adjustment_type = 'write_off' THEN
      UPDATE shipment_cod_account_ledger_totals
        SET approved_write_off_total = approved_write_off_total + NEW.amount
        WHERE shipment_id = NEW.shipment_id;
    END IF;
  END IF;
END//

CREATE TRIGGER trg_scodadj_no_delete
BEFORE DELETE ON shipment_cod_adjustments
FOR EACH ROW
BEGIN
  SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'COD adjustments cannot be deleted';
END//

DELIMITER ;

-- Bookify Phase 2.5D Remediation Batch 5: collection snapshot and account sync fix.
-- Apply once after Phase 2.5D.1-.4 and Batches 1-4.
-- MariaDB 10.4.32 / InnoDB. One-time additive migration; preserves all ledgers.

-- Replace D.4's trg_scce_limit_before_insert so collection limit checks use
-- current-read FOR UPDATE locks on shipment_cod_account_ledger_totals instead of
-- an unprotected consistent-read SUM() on shipment_cod_collection_events under
-- REPEATABLE READ, and verify cached current_expected_amount matches the ledger.
DELIMITER //

DROP TRIGGER IF EXISTS trg_scce_limit_before_insert//
CREATE TRIGGER trg_scce_limit_before_insert
BEFORE INSERT ON shipment_cod_collection_events
FOR EACH ROW
BEGIN
  DECLARE v_acct_status VARCHAR(32) DEFAULT NULL;
  DECLARE v_initial_due DECIMAL(10,2) DEFAULT NULL;
  DECLARE v_cached_due DECIMAL(10,2) DEFAULT NULL;
  DECLARE v_add_due DECIMAL(12,2) DEFAULT 0.00;
  DECLARE v_red_due DECIMAL(12,2) DEFAULT 0.00;
  DECLARE v_write_off DECIMAL(12,2) DEFAULT 0.00;
  DECLARE v_collected DECIMAL(12,2) DEFAULT 0.00;
  DECLARE v_authoritative_due DECIMAL(12,2) DEFAULT 0.00;

  SELECT status, initial_expected_amount, current_expected_amount
    INTO v_acct_status, v_initial_due, v_cached_due
    FROM shipment_cod_accounts
    WHERE shipment_id = NEW.shipment_id
    FOR UPDATE;
  IF v_initial_due IS NULL THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'COD account is missing';
  END IF;
  IF v_acct_status IN ('cancelled','not_due') THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Cannot record COD collection for a closed COD account';
  END IF;

  INSERT IGNORE INTO shipment_cod_account_ledger_totals (shipment_id) VALUES (NEW.shipment_id);
  SELECT approved_additional_due_total, approved_reduce_due_total, approved_write_off_total, collected_total
    INTO v_add_due, v_red_due, v_write_off, v_collected
    FROM shipment_cod_account_ledger_totals
    WHERE shipment_id = NEW.shipment_id
    FOR UPDATE;

  SET v_authoritative_due = v_initial_due + v_add_due - v_red_due - v_write_off;
  IF v_cached_due <> v_authoritative_due THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'COD account expected amount is out of sync with approved adjustments';
  END IF;

  IF NEW.amount_collected > GREATEST(v_authoritative_due - v_collected, 0.00) THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Collection exceeds outstanding shipment COD due';
  END IF;
END//

DELIMITER ;

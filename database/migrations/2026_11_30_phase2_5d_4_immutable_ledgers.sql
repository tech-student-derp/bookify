-- Bookify Phase 2.5D.4: database guards for append-only financial and fulfillment evidence.
-- Apply once, after 2.5D.1-.3. MariaDB 10.4 supports SIGNAL in triggers.

-- Serialize collection checks on the shipment account so two concurrent inserts
-- cannot exceed the current due. The application must still recalculate the due
-- summary from approved adjustments and hold this transaction through commit.
DELIMITER //
CREATE TRIGGER trg_scce_limit_before_insert BEFORE INSERT ON shipment_cod_collection_events
FOR EACH ROW
BEGIN
  DECLARE v_due DECIMAL(10,2) DEFAULT NULL;
  DECLARE v_collected DECIMAL(10,2) DEFAULT 0.00;
  SELECT current_expected_amount INTO v_due
    FROM shipment_cod_accounts WHERE shipment_id = NEW.shipment_id FOR UPDATE;
  IF v_due IS NULL THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'COD account is missing';
  END IF;
  SELECT COALESCE(SUM(amount_collected), 0.00) INTO v_collected
    FROM shipment_cod_collection_events WHERE shipment_id = NEW.shipment_id;
  IF NEW.amount_collected > GREATEST(v_due - v_collected, 0.00) THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Collection exceeds outstanding shipment COD due';
  END IF;
END//

-- A collection can be split across remittance batches, but its aggregate active
-- allocations cannot exceed immutable collected cash. Locking the event serializes
-- competing allocations. Allocations must precede the batch_submitted event.
CREATE TRIGGER trg_cra_limit_before_insert BEFORE INSERT ON cod_remittance_allocations
FOR EACH ROW
BEGIN
  DECLARE v_collected DECIMAL(10,2) DEFAULT NULL;
  DECLARE v_allocated DECIMAL(10,2) DEFAULT 0.00;
  DECLARE v_batch_status VARCHAR(32) DEFAULT NULL;
  DECLARE v_submitted_events INT DEFAULT 0;
  SELECT amount_collected INTO v_collected
    FROM shipment_cod_collection_events WHERE id = NEW.collection_event_id FOR UPDATE;
  SELECT status INTO v_batch_status
    FROM cod_remittance_batches WHERE id = NEW.batch_id FOR UPDATE;
  IF v_collected IS NULL OR v_batch_status <> 'submitted' THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Collection or open remittance batch is unavailable';
  END IF;
  SELECT COUNT(*) INTO v_submitted_events FROM cod_reconciliation_events
    WHERE batch_id = NEW.batch_id AND event_type = 'batch_submitted';
  IF v_submitted_events > 0 THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Submitted remittance allocations are frozen';
  END IF;
  SELECT COALESCE(SUM(a.amount_allocated), 0.00) INTO v_allocated
    FROM cod_remittance_allocations a
    JOIN cod_remittance_batches b ON b.id = a.batch_id
    WHERE a.collection_event_id = NEW.collection_event_id AND b.status <> 'void';
  IF NEW.amount_allocated > GREATEST(v_collected - v_allocated, 0.00) THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Remittance exceeds unallocated collected cash';
  END IF;
END//

-- Approval and issuance are not implemented by this DDL. These guards protect
-- any future issuer from exceeding the component approval or exact paid basis.
CREATE TRIGGER trg_scre_paid_cap_before_insert BEFORE INSERT ON shipment_cod_refund_events
FOR EACH ROW
BEGIN
  DECLARE v_approved DECIMAL(10,2) DEFAULT NULL;
  DECLARE v_type VARCHAR(32) DEFAULT NULL;
  DECLARE v_item BIGINT UNSIGNED DEFAULT NULL;
  DECLARE v_shipment BIGINT UNSIGNED DEFAULT NULL;
  DECLARE v_request_status VARCHAR(32) DEFAULT NULL;
  DECLARE v_paid DECIMAL(10,2) DEFAULT 0.00;
  DECLARE v_issued_component DECIMAL(10,2) DEFAULT 0.00;
  DECLARE v_issued_basis DECIMAL(10,2) DEFAULT 0.00;
  SELECT c.amount_approved, c.component_type, c.order_item_id, c.shipment_id, r.status
    INTO v_approved, v_type, v_item, v_shipment, v_request_status
    FROM shipment_cod_refund_components c
    JOIN shipment_cod_refund_requests r ON r.id = c.refund_request_id
    WHERE c.id = NEW.refund_component_id AND c.refund_request_id = NEW.refund_request_id
    FOR UPDATE;
  IF v_approved IS NULL OR v_request_status NOT IN ('approved_pending_issue','partially_issued') THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Refund obligation is not approved for issuance';
  END IF;
  SELECT current_expected_amount INTO v_paid
    FROM shipment_cod_accounts WHERE shipment_id = v_shipment FOR UPDATE;
  SELECT COALESCE(SUM(amount_paid), 0.00) INTO v_paid
    FROM shipment_cod_collection_allocations
    WHERE shipment_id = v_shipment AND component_type = v_type
      AND ((v_type = 'book_price' AND order_item_id = v_item)
        OR (v_type = 'delivery_fee' AND order_item_id IS NULL));
  SELECT COALESCE(SUM(amount_refunded), 0.00) INTO v_issued_component
    FROM shipment_cod_refund_events WHERE refund_component_id = NEW.refund_component_id;
  SELECT COALESCE(SUM(e.amount_refunded), 0.00) INTO v_issued_basis
    FROM shipment_cod_refund_events e
    JOIN shipment_cod_refund_components c ON c.id = e.refund_component_id
    WHERE c.shipment_id = v_shipment AND c.component_type = v_type
      AND (c.order_item_id <=> v_item);
  IF v_issued_component + NEW.amount_refunded > v_approved THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Refund exceeds approved component amount';
  END IF;
  IF v_issued_basis + NEW.amount_refunded > v_paid THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Refund exceeds actual paid component allocations';
  END IF;
END//

-- Approving component amounts is serialized on the COD account. This protects
-- repeated obligations against their exact paid item/fee allocation basis.
CREATE TRIGGER trg_scrc_paid_cap_before_insert BEFORE INSERT ON shipment_cod_refund_components
FOR EACH ROW
BEGIN
  IF NEW.amount_approved IS NOT NULL THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Create refund components unapproved; approve in a locked obligation transaction';
  END IF;
END//

CREATE TRIGGER trg_scrc_paid_cap_before_update BEFORE UPDATE ON shipment_cod_refund_components
FOR EACH ROW
BEGIN
  DECLARE v_locked_shipment BIGINT UNSIGNED DEFAULT NULL;
  DECLARE v_existing_approved DECIMAL(10,2) DEFAULT 0.00;
  DECLARE v_paid DECIMAL(10,2) DEFAULT 0.00;
  IF NEW.amount_approved IS NOT NULL THEN
    SELECT shipment_id INTO v_locked_shipment FROM shipment_cod_accounts
      WHERE shipment_id = NEW.shipment_id FOR UPDATE;
    SELECT COALESCE(SUM(c.amount_approved), 0.00) INTO v_existing_approved
      FROM shipment_cod_refund_components c
      JOIN shipment_cod_refund_requests r ON r.id = c.refund_request_id
      WHERE c.shipment_id = NEW.shipment_id AND c.component_type = NEW.component_type
        AND (c.order_item_id <=> NEW.order_item_id) AND c.id <> OLD.id
        AND r.status IN ('approved_pending_issue','partially_issued','issued');
    SELECT COALESCE(SUM(amount_paid), 0.00) INTO v_paid
      FROM shipment_cod_collection_allocations
      WHERE shipment_id = NEW.shipment_id AND component_type = NEW.component_type
        AND (order_item_id <=> NEW.order_item_id);
    IF v_existing_approved + NEW.amount_approved > v_paid THEN
      SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Approved refunds exceed actual paid component allocations';
    END IF;
  END IF;
END//

-- A shipment obligation cannot be approved unless its component sums, customer
-- request, and due-reduction source agree. Cross-shipment request totals remain
-- a single locked-order application invariant.
CREATE TRIGGER trg_scrr_approval_guard_before_insert BEFORE INSERT ON shipment_cod_refund_requests
FOR EACH ROW
BEGIN
  IF NEW.status <> 'pending_approval' OR NEW.amount_approved IS NOT NULL OR NEW.approved_by IS NOT NULL OR NEW.approved_at IS NOT NULL THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'New refund obligations must begin pending approval';
  END IF;
END//

CREATE TRIGGER trg_scrr_approval_guard_before_update BEFORE UPDATE ON shipment_cod_refund_requests
FOR EACH ROW
BEGIN
  DECLARE v_locked_shipment BIGINT UNSIGNED DEFAULT NULL;
  DECLARE v_adjustment_amount DECIMAL(10,2) DEFAULT NULL;
  DECLARE v_adjustment_type VARCHAR(32) DEFAULT NULL;
  DECLARE v_adjustment_status VARCHAR(32) DEFAULT NULL;
  DECLARE v_customer_status VARCHAR(32) DEFAULT NULL;
  DECLARE v_customer_amount DECIMAL(10,2) DEFAULT NULL;
  DECLARE v_customer_currency CHAR(3) DEFAULT NULL;
  DECLARE v_requested_components DECIMAL(10,2) DEFAULT 0.00;
  DECLARE v_approved_components DECIMAL(10,2) DEFAULT 0.00;
  DECLARE v_invalid_basis INT DEFAULT 0;
  IF NEW.status IN ('approved_pending_issue','partially_issued','issued') THEN
    SELECT shipment_id INTO v_locked_shipment FROM shipment_cod_accounts
      WHERE shipment_id = NEW.shipment_id FOR UPDATE;
    SELECT amount, adjustment_type, status INTO v_adjustment_amount, v_adjustment_type, v_adjustment_status
      FROM shipment_cod_adjustments WHERE id = NEW.source_adjustment_id AND shipment_id = NEW.shipment_id FOR UPDATE;
    SELECT status, requested_amount, currency INTO v_customer_status, v_customer_amount, v_customer_currency
      FROM refund_requests WHERE id = NEW.source_refund_request_id AND order_id = NEW.order_id AND customer_id = NEW.requested_by FOR UPDATE;
    SELECT COALESCE(SUM(amount_requested), 0.00), COALESCE(SUM(amount_approved), 0.00)
      INTO v_requested_components, v_approved_components
      FROM shipment_cod_refund_components WHERE refund_request_id = NEW.id;
    IF v_adjustment_amount IS NULL OR v_adjustment_type <> 'reduce_due' OR v_adjustment_status <> 'approved'
      OR v_customer_status <> 'approved' OR v_customer_amount IS NULL OR v_customer_currency <> NEW.currency
      OR NEW.amount_approved IS NULL OR NEW.amount_approved > v_adjustment_amount
      OR v_requested_components <> NEW.amount_requested OR v_approved_components <> NEW.amount_approved THEN
      SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Refund approval does not match approved request, due reduction, or component totals';
    END IF;
    SELECT COUNT(*) INTO v_invalid_basis
      FROM shipment_cod_refund_components c
      WHERE c.refund_request_id = NEW.id AND c.amount_approved IS NOT NULL
        AND c.amount_approved + COALESCE((
          SELECT SUM(c2.amount_approved)
          FROM shipment_cod_refund_components c2
          JOIN shipment_cod_refund_requests r2 ON r2.id = c2.refund_request_id
          WHERE c2.shipment_id = c.shipment_id AND c2.component_type = c.component_type
            AND (c2.order_item_id <=> c.order_item_id) AND c2.refund_request_id <> NEW.id
            AND r2.status IN ('approved_pending_issue','partially_issued','issued')
        ), 0.00) > COALESCE((
          SELECT SUM(a.amount_paid) FROM shipment_cod_collection_allocations a
          WHERE a.shipment_id = c.shipment_id AND a.component_type = c.component_type
            AND (a.order_item_id <=> c.order_item_id)
        ), 0.00);
    IF v_invalid_basis > 0 THEN
      SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Approved refund obligations exceed actual paid component allocations';
    END IF;
  END IF;
END//

-- Legacy order payment behavior is untouched. For COD shipment-v1 orders, guard
-- the existing pending/paid summary against early settlement. This checks the
-- account, retained collection, remittance, discrepancy, and refund ledgers.
CREATE TRIGGER trg_orders_cod_paid_insert_guard BEFORE INSERT ON orders
FOR EACH ROW
BEGIN
  IF NEW.fulfillment_model = 'shipment_v1' AND NEW.payment_method = 'cash_on_delivery'
    AND NEW.payment_status = 'paid' THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Shipment COD orders must be created pending';
  END IF;
END//

CREATE TRIGGER trg_orders_cod_paid_update_guard BEFORE UPDATE ON orders
FOR EACH ROW
BEGIN
  DECLARE v_shipment_count INT DEFAULT 0;
  DECLARE v_blocked_count INT DEFAULT 0;
  IF NEW.fulfillment_model = 'shipment_v1' AND NEW.payment_method = 'cash_on_delivery'
    AND NEW.payment_status = 'paid' AND (OLD.payment_status IS NULL OR OLD.payment_status <> 'paid') THEN
    SELECT COUNT(*) INTO v_shipment_count FROM order_shipments WHERE order_id = NEW.id;
    IF v_shipment_count = 0 THEN
      SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Shipment COD order has no shipments';
    END IF;
    SELECT COUNT(*) INTO v_blocked_count
      FROM order_shipments s
      LEFT JOIN shipment_cod_accounts ca ON ca.shipment_id = s.id
      WHERE s.order_id = NEW.id AND (
        ca.shipment_id IS NULL OR ca.status <> 'reconciled'
        OR (COALESCE((SELECT SUM(c.amount_collected) FROM shipment_cod_collection_events c WHERE c.shipment_id = s.id), 0.00)
          - COALESCE((SELECT SUM(rf.amount_refunded) FROM shipment_cod_refund_events rf WHERE rf.shipment_id = s.id), 0.00)) <> ca.current_expected_amount
        OR EXISTS (
          SELECT 1 FROM shipment_cod_collection_events c
          WHERE c.shipment_id = s.id AND c.amount_collected > COALESCE((
            SELECT SUM(a.amount_allocated) FROM cod_remittance_allocations a
            JOIN cod_remittance_batches b ON b.id = a.batch_id
            WHERE a.collection_event_id = c.id AND b.status <> 'void'
          ), 0.00)
        )
        OR EXISTS (SELECT 1 FROM shipment_cod_discrepancy_cases d WHERE d.shipment_id = s.id AND d.status = 'open')
        OR EXISTS (
          SELECT 1 FROM shipment_cod_discrepancy_cases d
          JOIN cod_remittance_allocations a ON a.batch_id = d.batch_id
          WHERE a.shipment_id = s.id AND d.status = 'open'
        )
        OR EXISTS (
          SELECT 1 FROM cod_remittance_allocations a
          JOIN cod_remittance_batches b ON b.id = a.batch_id
          WHERE a.shipment_id = s.id AND b.status <> 'reconciled'
        )
        OR EXISTS (
          SELECT 1 FROM shipment_cod_refund_requests rr
          WHERE rr.shipment_id = s.id AND rr.amount_approved IS NOT NULL
            AND rr.amount_approved > COALESCE((
              SELECT SUM(re.amount_refunded) FROM shipment_cod_refund_events re WHERE re.refund_request_id = rr.id
            ), 0.00)
        )
      );
    IF v_blocked_count > 0 THEN
      SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'COD order has unsettled shipment, cash, discrepancy, or refund obligations';
    END IF;
  END IF;
END//
DELIMITER ;

CREATE TRIGGER trg_oife_no_update BEFORE UPDATE ON order_item_fulfillment_events
FOR EACH ROW SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Fulfillment events are append-only';
CREATE TRIGGER trg_oife_no_delete BEFORE DELETE ON order_item_fulfillment_events
FOR EACH ROW SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Fulfillment events are append-only';

CREATE TRIGGER trg_schhae_no_update BEFORE UPDATE ON shipment_cod_cash_handler_assignment_events
FOR EACH ROW SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Cash handler assignment events are append-only';
CREATE TRIGGER trg_schhae_no_delete BEFORE DELETE ON shipment_cod_cash_handler_assignment_events
FOR EACH ROW SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Cash handler assignment events are append-only';

CREATE TRIGGER trg_scodadje_no_update BEFORE UPDATE ON shipment_cod_adjustment_events
FOR EACH ROW SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'COD adjustment events are append-only';
CREATE TRIGGER trg_scodadje_no_delete BEFORE DELETE ON shipment_cod_adjustment_events
FOR EACH ROW SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'COD adjustment events are append-only';

CREATE TRIGGER trg_scce_no_update BEFORE UPDATE ON shipment_cod_collection_events
FOR EACH ROW SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'COD collection events are append-only';
CREATE TRIGGER trg_scce_no_delete BEFORE DELETE ON shipment_cod_collection_events
FOR EACH ROW SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'COD collection events are append-only';

CREATE TRIGGER trg_scca_no_update BEFORE UPDATE ON shipment_cod_collection_allocations
FOR EACH ROW SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Collection allocations are append-only';
CREATE TRIGGER trg_scca_no_delete BEFORE DELETE ON shipment_cod_collection_allocations
FOR EACH ROW SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Collection allocations are append-only';

CREATE TRIGGER trg_cra_no_update BEFORE UPDATE ON cod_remittance_allocations
FOR EACH ROW SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Remittance allocations are append-only';
CREATE TRIGGER trg_cra_no_delete BEFORE DELETE ON cod_remittance_allocations
FOR EACH ROW SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Remittance allocations are append-only';

CREATE TRIGGER trg_scde_no_update BEFORE UPDATE ON shipment_cod_discrepancy_events
FOR EACH ROW SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Discrepancy events are append-only';
CREATE TRIGGER trg_scde_no_delete BEFORE DELETE ON shipment_cod_discrepancy_events
FOR EACH ROW SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Discrepancy events are append-only';

CREATE TRIGGER trg_cre_no_update BEFORE UPDATE ON cod_reconciliation_events
FOR EACH ROW SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Reconciliation events are append-only';
CREATE TRIGGER trg_cre_no_delete BEFORE DELETE ON cod_reconciliation_events
FOR EACH ROW SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Reconciliation events are append-only';

CREATE TRIGGER trg_scrre_no_update BEFORE UPDATE ON shipment_cod_refund_request_events
FOR EACH ROW SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Refund request events are append-only';
CREATE TRIGGER trg_scrre_no_delete BEFORE DELETE ON shipment_cod_refund_request_events
FOR EACH ROW SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Refund request events are append-only';

CREATE TRIGGER trg_scre_no_update BEFORE UPDATE ON shipment_cod_refund_events
FOR EACH ROW SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Refund issue events are append-only';
CREATE TRIGGER trg_scre_no_delete BEFORE DELETE ON shipment_cod_refund_events
FOR EACH ROW SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Refund issue events are append-only';

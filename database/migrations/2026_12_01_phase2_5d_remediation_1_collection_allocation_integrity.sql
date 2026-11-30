-- Phase 2.5D Remediation Batch 1: collection allocation integrity.
-- Apply once after all Phase 2.5D migrations. MariaDB 10.4.32 / InnoDB.
-- Existing allocation rows receive NULL metadata and are retained without guesses.

ALTER TABLE order_items
  ADD UNIQUE KEY uq_order_items_id_shipment_format (id, shipment_id, format_snapshot);

ALTER TABLE shipment_destination_revision_fees
  ADD UNIQUE KEY uq_sdrf_id_shipment_fee (id, shipment_id, delivery_fee);

ALTER TABLE shipment_cod_collection_allocations
  ADD COLUMN order_id BIGINT UNSIGNED NULL AFTER shipment_id,
  ADD COLUMN item_format_snapshot ENUM('Physical','E-book') NULL AFTER order_item_id,
  ADD COLUMN delivery_fee_source ENUM('checkout','destination_revision') NULL AFTER component_key,
  ADD COLUMN source_destination_revision_fee_id BIGINT UNSIGNED NULL AFTER delivery_fee_source,
  ADD COLUMN delivery_fee_amount DECIMAL(10,2) NULL AFTER source_destination_revision_fee_id,
  ADD KEY idx_scca_item_format (order_item_id, shipment_id, item_format_snapshot),
  ADD KEY idx_scca_shipment_order (shipment_id, order_id),
  ADD KEY idx_scca_revision_fee (source_destination_revision_fee_id, shipment_id, delivery_fee_amount),
  ADD KEY idx_scca_fee_component (shipment_id, component_type, delivery_fee_source, delivery_fee_amount),
  ADD CONSTRAINT chk_scca_integrity_metadata CHECK (
    (item_format_snapshot IS NULL AND delivery_fee_source IS NULL
      AND source_destination_revision_fee_id IS NULL AND delivery_fee_amount IS NULL)
    OR (component_type = 'book_price' AND item_format_snapshot = 'Physical'
      AND delivery_fee_source IS NULL AND source_destination_revision_fee_id IS NULL
      AND delivery_fee_amount IS NULL)
    OR (component_type = 'delivery_fee' AND item_format_snapshot IS NULL
      AND delivery_fee_amount > 0 AND
      ((delivery_fee_source = 'checkout' AND source_destination_revision_fee_id IS NULL)
       OR (delivery_fee_source = 'destination_revision' AND source_destination_revision_fee_id IS NOT NULL)))
  ),
  ADD CONSTRAINT fk_scca_physical_item FOREIGN KEY (order_item_id, shipment_id, item_format_snapshot)
    REFERENCES order_items (id, shipment_id, format_snapshot) ON DELETE RESTRICT ON UPDATE RESTRICT,
  ADD CONSTRAINT fk_scca_shipment_order FOREIGN KEY (shipment_id, order_id)
    REFERENCES order_shipments (id, order_id) ON DELETE RESTRICT ON UPDATE RESTRICT,
  ADD CONSTRAINT fk_scca_revision_fee FOREIGN KEY (source_destination_revision_fee_id, shipment_id, delivery_fee_amount)
    REFERENCES shipment_destination_revision_fees (id, shipment_id, delivery_fee) ON DELETE RESTRICT ON UPDATE RESTRICT;

-- Mutable derived counters provide current-read lock targets. The one-time
-- aggregation copies only sums of existing immutable allocations; it creates no
-- collection/allocation events and invents no historical payment detail.
CREATE TABLE shipment_cod_collection_allocation_totals (
  collection_event_id BIGINT UNSIGNED NOT NULL,
  shipment_id BIGINT UNSIGNED NOT NULL,
  allocated_amount DECIMAL(12,2) NOT NULL DEFAULT 0.00,
  updated_at DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP ON UPDATE CURRENT_TIMESTAMP,
  PRIMARY KEY (collection_event_id),
  UNIQUE KEY uq_sccat_event_shipment (collection_event_id, shipment_id),
  KEY idx_sccat_shipment (shipment_id),
  CONSTRAINT chk_sccat_amount CHECK (allocated_amount >= 0),
  CONSTRAINT fk_sccat_collection FOREIGN KEY (collection_event_id, shipment_id)
    REFERENCES shipment_cod_collection_events (id, shipment_id) ON DELETE RESTRICT ON UPDATE RESTRICT
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

CREATE TABLE shipment_cod_component_allocation_totals (
  shipment_id BIGINT UNSIGNED NOT NULL,
  component_key VARCHAR(64) NOT NULL,
  component_type ENUM('book_price','delivery_fee') NOT NULL,
  order_item_id BIGINT UNSIGNED NULL,
  allocated_amount DECIMAL(12,2) NOT NULL DEFAULT 0.00,
  updated_at DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP ON UPDATE CURRENT_TIMESTAMP,
  PRIMARY KEY (shipment_id, component_key),
  KEY idx_scccat_item (order_item_id, shipment_id),
  KEY idx_scccat_type (shipment_id, component_type),
  CONSTRAINT chk_scccat_amount CHECK (allocated_amount >= 0),
  CONSTRAINT chk_scccat_component CHECK (
    (component_type = 'book_price' AND order_item_id IS NOT NULL AND component_key = CONCAT('item:', order_item_id))
    OR (component_type = 'delivery_fee' AND order_item_id IS NULL AND component_key = 'shipment_delivery_fee')
  ),
  CONSTRAINT fk_scccat_shipment FOREIGN KEY (shipment_id)
    REFERENCES order_shipments (id) ON DELETE RESTRICT ON UPDATE RESTRICT,
  CONSTRAINT fk_scccat_item FOREIGN KEY (order_item_id, shipment_id)
    REFERENCES order_items (id, shipment_id) ON DELETE RESTRICT ON UPDATE RESTRICT
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

INSERT INTO shipment_cod_collection_allocation_totals (collection_event_id, shipment_id, allocated_amount)
SELECT collection_event_id, shipment_id, SUM(amount_paid)
FROM shipment_cod_collection_allocations
GROUP BY collection_event_id, shipment_id;

INSERT INTO shipment_cod_component_allocation_totals (shipment_id, component_key, component_type, order_item_id, allocated_amount)
SELECT shipment_id,
       CASE WHEN component_type = 'book_price' THEN CONCAT('item:', order_item_id) ELSE 'shipment_delivery_fee' END,
       component_type,
       CASE WHEN component_type = 'book_price' THEN order_item_id ELSE NULL END,
       SUM(amount_paid)
FROM shipment_cod_collection_allocations
GROUP BY shipment_id, component_type,
         CASE WHEN component_type = 'book_price' THEN CONCAT('item:', order_item_id) ELSE 'shipment_delivery_fee' END,
         CASE WHEN component_type = 'book_price' THEN order_item_id ELSE NULL END;

DELIMITER //
CREATE TRIGGER trg_scca_integrity_before_insert
BEFORE INSERT ON shipment_cod_collection_allocations
FOR EACH ROW
BEGIN
  DECLARE v_order_id BIGINT UNSIGNED DEFAULT NULL;
  DECLARE v_original_fee DECIMAL(10,2) DEFAULT NULL;
  DECLARE v_shipment_currency CHAR(3) CHARACTER SET ascii DEFAULT NULL;
  DECLARE v_collection_amount DECIMAL(10,2) DEFAULT NULL;
  DECLARE v_event_allocated DECIMAL(10,2) DEFAULT 0.00;
  DECLARE v_basis_amount DECIMAL(10,2) DEFAULT NULL;
  DECLARE v_basis_allocated DECIMAL(10,2) DEFAULT 0.00;
  DECLARE v_item_format VARCHAR(16) DEFAULT NULL;
  DECLARE v_active_revision_id BIGINT UNSIGNED DEFAULT 0;
  DECLARE v_revision_status VARCHAR(16) DEFAULT NULL;
  DECLARE v_revision_active_slot TINYINT DEFAULT NULL;
  DECLARE v_revision_order_id BIGINT UNSIGNED DEFAULT NULL;

  IF NEW.amount_paid <= 0 THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Collection allocations must be greater than zero';
  END IF;

  -- New rows carry order_id so the first read can lock in the documented
  -- order -> shipment -> collection order without creating a stale RR snapshot.
  IF NEW.order_id IS NULL THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Allocation order is required';
  END IF;
  SELECT id INTO v_order_id FROM orders WHERE id = NEW.order_id FOR UPDATE;
  IF v_order_id IS NULL THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Allocation order does not exist';
  END IF;
  SELECT delivery_fee, currency INTO v_original_fee, v_shipment_currency
    FROM order_shipments WHERE id = NEW.shipment_id AND order_id = NEW.order_id FOR UPDATE;
  IF v_shipment_currency IS NULL THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Allocation shipment does not belong to this order';
  END IF;

  IF NEW.currency <> v_shipment_currency THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Allocation currency does not match shipment currency';
  END IF;

  SELECT amount_collected INTO v_collection_amount
    FROM shipment_cod_collection_events
    WHERE id = NEW.collection_event_id AND shipment_id = NEW.shipment_id FOR UPDATE;
  IF v_collection_amount IS NULL THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Collection event does not belong to this shipment';
  END IF;
  INSERT IGNORE INTO shipment_cod_collection_allocation_totals
    (collection_event_id, shipment_id, allocated_amount)
    VALUES (NEW.collection_event_id, NEW.shipment_id, 0.00);
  SELECT allocated_amount INTO v_event_allocated
    FROM shipment_cod_collection_allocation_totals
    WHERE collection_event_id = NEW.collection_event_id FOR UPDATE;
  IF v_event_allocated + NEW.amount_paid > v_collection_amount THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Collection allocations exceed the collected event amount';
  END IF;

  IF NEW.component_type = 'book_price' THEN
    IF NEW.order_item_id IS NULL OR NEW.item_format_snapshot IS NULL OR NEW.item_format_snapshot <> 'Physical'
      OR NEW.component_key <> CONCAT('item:', NEW.order_item_id)
      OR NEW.delivery_fee_source IS NOT NULL OR NEW.source_destination_revision_fee_id IS NOT NULL
      OR NEW.delivery_fee_amount IS NOT NULL THEN
      SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Book-price allocation must identify a physical item in this shipment';
    END IF;
    SELECT format_snapshot, unit_price * quantity INTO v_item_format, v_basis_amount
      FROM order_items WHERE id = NEW.order_item_id AND shipment_id = NEW.shipment_id FOR UPDATE;
    IF v_item_format <> 'Physical' OR v_basis_amount IS NULL THEN
      SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Book-price allocation item is not a physical item in this shipment';
    END IF;
    INSERT IGNORE INTO shipment_cod_component_allocation_totals
      (shipment_id, component_key, component_type, order_item_id, allocated_amount)
      VALUES (NEW.shipment_id, NEW.component_key, 'book_price', NEW.order_item_id, 0.00);
    SELECT allocated_amount INTO v_basis_allocated
      FROM shipment_cod_component_allocation_totals
      WHERE shipment_id = NEW.shipment_id AND component_key = NEW.component_key FOR UPDATE;
    IF v_basis_allocated + NEW.amount_paid > v_basis_amount THEN
      SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Book-price allocations exceed the captured physical item amount';
    END IF;
  ELSEIF NEW.component_type = 'delivery_fee' THEN
    IF NEW.order_item_id IS NOT NULL OR NEW.item_format_snapshot IS NOT NULL
      OR NEW.component_key <> 'shipment_delivery_fee' OR NEW.delivery_fee_amount IS NULL THEN
      SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Delivery-fee allocation must identify the shipment delivery-fee component';
    END IF;
    SELECT COALESCE(MAX(id), 0) INTO v_active_revision_id
      FROM order_destination_revisions
      WHERE order_id = v_order_id AND status = 'approved' AND active_slot = 1;
    IF NEW.delivery_fee_source = 'checkout' THEN
      IF NEW.source_destination_revision_fee_id IS NOT NULL
        OR NEW.delivery_fee_amount <> v_original_fee OR v_active_revision_id <> 0 THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Checkout delivery-fee allocation does not match the effective shipment fee';
      END IF;
      SET v_basis_amount = v_original_fee;
    ELSEIF NEW.delivery_fee_source = 'destination_revision' THEN
      SELECT r.status, r.active_slot, f.order_id, f.delivery_fee
        INTO v_revision_status, v_revision_active_slot, v_revision_order_id, v_basis_amount
        FROM shipment_destination_revision_fees f
        JOIN order_destination_revisions r ON r.id = f.destination_revision_id
        WHERE f.id = NEW.source_destination_revision_fee_id AND f.shipment_id = NEW.shipment_id FOR UPDATE;
      IF v_revision_status <> 'approved' OR v_revision_active_slot <> 1
        OR v_revision_order_id <> v_order_id OR v_active_revision_id = 0
        OR v_basis_amount <> NEW.delivery_fee_amount THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Destination-revision fee is not the active approved shipment fee';
      END IF;
    ELSE
      SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Delivery-fee source is required';
    END IF;
    INSERT IGNORE INTO shipment_cod_component_allocation_totals
      (shipment_id, component_key, component_type, order_item_id, allocated_amount)
      VALUES (NEW.shipment_id, NEW.component_key, 'delivery_fee', NULL, 0.00);
    SELECT allocated_amount INTO v_basis_allocated
      FROM shipment_cod_component_allocation_totals
      WHERE shipment_id = NEW.shipment_id AND component_key = NEW.component_key FOR UPDATE;
    IF v_basis_allocated + NEW.amount_paid > v_basis_amount THEN
      SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Delivery-fee allocations exceed the effective shipment fee';
    END IF;
  ELSE
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Unknown collection allocation component';
  END IF;
END//

CREATE TRIGGER trg_scca_totals_after_insert
AFTER INSERT ON shipment_cod_collection_allocations
FOR EACH ROW
BEGIN
  UPDATE shipment_cod_collection_allocation_totals
    SET allocated_amount = allocated_amount + NEW.amount_paid
    WHERE collection_event_id = NEW.collection_event_id;
  UPDATE shipment_cod_component_allocation_totals
    SET allocated_amount = allocated_amount + NEW.amount_paid
    WHERE shipment_id = NEW.shipment_id AND component_key = NEW.component_key;
END//
DELIMITER ;

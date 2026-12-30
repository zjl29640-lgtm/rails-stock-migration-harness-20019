# frozen_string_literal: true

# Goods receiving against supplier shipments. A receipt adds a new
# lot, lifts the on hand count, closes the shipment line, and
# writes the audit and notification records operators expect.
class ReceivingService
  def initialize(store)
    @store = store
    @audit = AuditTrail.new(store)
    @outbox = NotificationOutbox.new(store)
  end

  def receive(shipment_id:, lot_id:, quantity:, expires_on:, actor: "receiving")
    shipment = @store.shipments.fetch(shipment_id)
    validate_receipt(shipment, lot_id, quantity, expires_on)
    receipt = nil
    @store.transaction do
      part = @store.part(shipment[:sku])
      part[:lots] << { lot_id: lot_id, quantity: quantity, expires_on: expires_on }
      part[:on_hand] += quantity
      shipment[:received_quantity] = shipment.fetch(:received_quantity, 0) + quantity
      shipment[:status] = shipment[:received_quantity] >= shipment[:quantity] ? "received" : "partial"
      receipt = {
        id: @store.next_receipt_id, shipment_id: shipment_id,
        sku: shipment[:sku], lot_id: lot_id, quantity: quantity,
        expires_on: expires_on, actor: actor
      }
      @store.receipts << receipt
      @audit.record("goods_received", actor: actor, subject: shipment[:sku],
                    details: { lot_id: lot_id, quantity: quantity })
    end
    receipt
  end

  def validate_receipt(shipment, lot_id, quantity, expires_on)
    errors = Validation.errors
    Validation.require_positive_integer(errors, "quantity", quantity)
    Validation.require_iso_date(errors, "expires_on", expires_on)
    Validation.require_present(errors, "lot_id", lot_id)
    part = @store.part(shipment[:sku])
    if part[:lots].any? { |lot| lot[:lot_id] == lot_id }
      errors.add("lot_id", "already exists for #{shipment[:sku]}")
    end
    outstanding = shipment[:quantity] - shipment.fetch(:received_quantity, 0)
    errors.add("quantity", "exceeds outstanding #{outstanding}") if quantity.to_i > outstanding
    errors.raise_if_any!
  end

  def outstanding(shipment_id)
    shipment = @store.shipments.fetch(shipment_id)
    shipment[:quantity] - shipment.fetch(:received_quantity, 0)
  end

  def open_shipments
    SupplierDirectory.new(@store).open_shipments
  end

  def receipts_for(sku)
    @store.receipts.select { |row| row[:sku] == sku }
  end

  def received_units(sku)
    receipts_for(sku).sum { |row| row[:quantity] }
  end

  def notify_low_stock_after_receipt(sku)
    part = @store.part(sku)
    return nil if part[:on_hand] > part.fetch(:reorder_point, 0)

    @outbox.low_stock_alert(part)
  end
end

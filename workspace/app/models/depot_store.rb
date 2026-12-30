# frozen_string_literal: true

require "json"

# Working set for the depot tables: parts with lots, orders with
# lines, reservations, suppliers, shipments, returns, counts,
# receipts, audit events, and the notification outbox. Rows load
# from the deterministic fixture and mirror into Postgres through
# the gateway when the live stack is configured.
class DepotStore
  attr_reader :parts, :orders, :reservations, :idempotency_keys,
              :suppliers, :shipments, :returns, :cycle_counts,
              :receipts, :audit_events, :outbox

  def initialize(seed)
    @parts = {}
    seed.fetch("parts").each do |row|
      @parts[row.fetch("sku")] = {
        sku: row.fetch("sku"),
        name: row.fetch("name"),
        zone: row["zone"],
        on_hand: row.fetch("on_hand"),
        reorder_point: row.fetch("reorder_point", 0),
        supplier_ref: row["supplier_ref"],
        unit_cost_cents: row.fetch("unit_cost_cents", 0),
        lots: row.fetch("lots").map do |lot|
          { lot_id: lot.fetch("lot_id"), quantity: lot.fetch("quantity"),
            expires_on: lot.fetch("expires_on") }
        end
      }
    end
    @orders = {}
    seed.fetch("orders").each do |row|
      @orders[row.fetch("id")] = {
        id: row.fetch("id"),
        customer_ref: row.fetch("customer_ref"),
        status_code: row.fetch("status_code"),
        status: row["status"],
        total_cents: row.fetch("total_cents"),
        currency: row.fetch("currency"),
        lines: row.fetch("lines").map do |line|
          { sku: line.fetch("sku"), quantity: line.fetch("quantity"),
            unit_price_cents: line.fetch("unit_price_cents") }
        end
      }
    end
    @suppliers = {}
    Array(seed["suppliers"]).each do |row|
      @suppliers[row.fetch("ref")] = {
        ref: row.fetch("ref"), name: row.fetch("name"),
        lead_days: row.fetch("lead_days"),
        reliability_permille: row.fetch("reliability_permille", 900),
        currency: row.fetch("currency", "EUR")
      }
    end
    @shipments = {}
    Array(seed["shipments"]).each do |row|
      @shipments[row.fetch("id")] = {
        id: row.fetch("id"), supplier_ref: row.fetch("supplier_ref"),
        sku: row.fetch("sku"), quantity: row.fetch("quantity"),
        received_quantity: row.fetch("received_quantity", 0),
        expected_on: row.fetch("expected_on"),
        status: row.fetch("status", "in_transit")
      }
    end
    @returns = Array(seed["returns"]).map do |row|
      {
        id: row.fetch("id"), order_id: row.fetch("order_id"),
        sku: row.fetch("sku"), quantity: row.fetch("quantity"),
        condition: row.fetch("condition"),
        status: row.fetch("status", "awaiting_inspection"),
        actor: row.fetch("actor", "returns")
      }
    end
    @reservations = {}
    @idempotency_keys = {}
    @cycle_counts = []
    @receipts = []
    @audit_events = []
    @outbox = []
    @reservation_sequence = 5000
    @outbox_sequence = 0
    @receipt_sequence = 0
    @count_sequence = 0
    @return_sequence = @returns.map { |row| row[:id] }.max || 0
  end

  def self.from_fixture(path)
    new(JSON.parse(File.read(path)))
  end

  def part(sku)
    @parts.fetch(sku)
  end

  def order(order_id)
    @orders.fetch(order_id)
  end

  def stock_on_hand(sku)
    part(sku)[:on_hand]
  end

  def lot_quantity(sku, lot_id)
    part(sku)[:lots].find { |lot| lot[:lot_id] == lot_id }.fetch(:quantity)
  end

  def find_lot(sku, lot_id)
    part(sku)[:lots].find { |lot| lot[:lot_id] == lot_id }
  end

  def next_reservation_id
    @reservation_sequence += 1
  end

  def next_outbox_id
    @outbox_sequence += 1
  end

  def next_receipt_id
    @receipt_sequence += 1
  end

  def next_count_id
    @count_sequence += 1
  end

  def next_return_id
    @return_sequence += 1
  end

  def table_counts
    {
      "parts" => @parts.size, "orders" => @orders.size,
      "reservations" => @reservations.size,
      "suppliers" => @suppliers.size, "shipments" => @shipments.size,
      "returns" => @returns.size, "audit_events" => @audit_events.size,
      "outbox" => @outbox.size
    }
  end

  # Snapshot and restore every table when the block raises, giving
  # callers an all or nothing boundary around stock movement.
  def transaction
    snapshot = Marshal.dump(state)
    yield
  rescue StandardError
    restore(Marshal.load(snapshot))
    raise
  end

  def state
    [@parts, @orders, @reservations, @idempotency_keys, @suppliers,
     @shipments, @returns, @cycle_counts, @receipts, @audit_events,
     @outbox, @reservation_sequence, @outbox_sequence,
     @receipt_sequence, @count_sequence, @return_sequence]
  end

  def restore(values)
    @parts, @orders, @reservations, @idempotency_keys, @suppliers,
      @shipments, @returns, @cycle_counts, @receipts, @audit_events,
      @outbox, @reservation_sequence, @outbox_sequence,
      @receipt_sequence, @count_sequence, @return_sequence = values
  end
end

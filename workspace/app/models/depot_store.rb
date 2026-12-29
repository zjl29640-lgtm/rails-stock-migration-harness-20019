# frozen_string_literal: true

require "json"

# In-memory stand-in for the monolith database tables. The task package
# ships without a database server so the verifier can boot the domain
# core offline; table shapes mirror the legacy schema column names.
class DepotStore
  attr_reader :parts, :orders, :reservations, :idempotency_keys

  def initialize(seed)
    @parts = {}
    seed.fetch("parts").each do |row|
      @parts[row.fetch("sku")] = {
        sku: row.fetch("sku"),
        name: row.fetch("name"),
        on_hand: row.fetch("on_hand"),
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
    @reservations = {}
    @idempotency_keys = {}
    @reservation_sequence = 5000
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

  def next_reservation_id
    @reservation_sequence += 1
  end

  # Snapshot and restore every table when the block raises, mirroring
  # the transaction boundary the service layer is expected to provide.
  def transaction
    snapshot = Marshal.dump([@parts, @orders, @reservations,
                             @idempotency_keys, @reservation_sequence])
    yield
  rescue StandardError
    @parts, @orders, @reservations, @idempotency_keys,
      @reservation_sequence = Marshal.load(snapshot)
    raise
  end
end

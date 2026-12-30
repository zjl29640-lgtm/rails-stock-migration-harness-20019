# frozen_string_literal: true

# Customer returns inspection. Sellable units go back to the
# earliest open lot, damaged units are quarantined in the record,
# and every disposition writes an audit entry.
class ReturnsService
  CONDITIONS = %w[sellable damaged expired].freeze

  def initialize(store)
    @store = store
    @audit = AuditTrail.new(store)
  end

  def register(order_id:, sku:, quantity:, condition:, actor: "returns")
    errors = Validation.errors
    Validation.require_sku(errors, "sku", sku)
    Validation.require_positive_integer(errors, "quantity", quantity)
    Validation.require_inclusion(errors, "condition", condition, CONDITIONS)
    errors.raise_if_any!
    @store.order(order_id)
    row = {
      id: @store.next_return_id, order_id: order_id, sku: sku,
      quantity: quantity, condition: condition, status: "awaiting_inspection",
      actor: actor
    }
    @store.returns << row
    row
  end

  def inspect_return(return_id, actor: "inspector")
    row = find(return_id)
    return row unless row[:status] == "awaiting_inspection"

    @store.transaction do
      if row[:condition] == "sellable"
        restock(row)
        row[:status] = "restocked"
      else
        row[:status] = "quarantined"
      end
      @audit.record("return_inspected", actor: actor, subject: row[:sku],
                    details: { return_id: row[:id], status: row[:status] })
    end
    row
  end

  def restock(row)
    part = @store.part(row[:sku])
    lot = part[:lots].sort_by { |entry| entry[:expires_on].to_s }.first
    if lot.nil?
      lot = { lot_id: "RET-#{row[:id]}", quantity: 0, expires_on: "2027-06-01" }
      part[:lots] << lot
    end
    lot[:quantity] += row[:quantity]
    part[:on_hand] += row[:quantity]
  end

  def find(return_id)
    row = @store.returns.find { |entry| entry[:id] == return_id }
    raise KeyError, "unknown return #{return_id}" if row.nil?

    row
  end

  def pending
    @store.returns.select { |row| row[:status] == "awaiting_inspection" }
  end

  def restocked_units(sku)
    @store.returns.select { |row| row[:sku] == sku && row[:status] == "restocked" }
          .sum { |row| row[:quantity] }
  end

  def quarantined_units
    @store.returns.select { |row| row[:status] == "quarantined" }
          .sum { |row| row[:quantity] }
  end

  def summary
    {
      "returns" => @store.returns.size, "pending" => pending.size,
      "quarantined_units" => quarantined_units
    }
  end
end

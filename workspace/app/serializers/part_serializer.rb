# frozen_string_literal: true

# JSON shape for parts in the partner feed and stock board payloads.
class PartSerializer
  def initialize(store, today = nil)
    @store = store
    @today = today
    @lots = LotInventory.new(store)
    @helper = CatalogHelper.new
  end

  def as_json(part)
    {
      "sku" => part[:sku], "name" => part[:name], "zone" => part[:zone],
      "on_hand" => part[:on_hand],
      "reorder_point" => part.fetch(:reorder_point, 0),
      "supplier_ref" => part[:supplier_ref],
      "stock_badge" => @helper.stock_badge(part),
      "earliest_expiry" => @lots.earliest_expiry(part[:sku]),
      "lots" => lot_rows(part),
      "valuation_cents" => part[:on_hand] * part.fetch(:unit_cost_cents, 0)
    }
  end

  def lot_rows(part)
    @lots.lots_for(part[:sku]).map do |lot|
      row = {
        "lot_id" => lot[:lot_id], "quantity" => lot[:quantity],
        "expires_on" => lot[:expires_on]
      }
      if @today
        row["expiry_bucket"] = DateRules.expiry_bucket(lot[:expires_on], @today)
      end
      row
    end
  end

  def collection_json(parts)
    parts.map { |part| as_json(part) }
  end

  def board_json(rows)
    rows.map do |row|
      {
        "sku" => row[:sku], "on_hand" => row[:on_hand],
        "incoming" => row[:incoming], "expiry_bucket" => row[:expiry_bucket],
        "balanced" => row[:balanced]
      }
    end
  end
end

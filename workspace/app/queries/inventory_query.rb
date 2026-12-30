# frozen_string_literal: true

# Combined stock position rows joining catalog, lots, suppliers, and
# incoming shipments for the daily operations board.
class InventoryQuery
  def initialize(store)
    @store = store
    @catalog = PartCatalog.new(store)
    @lots = LotInventory.new(store)
    @suppliers = SupplierDirectory.new(store)
  end

  def position(sku, today)
    part = @store.part(sku)
    {
      sku: sku, name: part[:name], zone: part[:zone],
      on_hand: part[:on_hand], lot_total: @lots.available(sku),
      earliest_expiry: @lots.earliest_expiry(sku),
      expiry_bucket: bucket_for(sku, today),
      reorder_point: part.fetch(:reorder_point, 0),
      incoming: @suppliers.incoming_units(sku),
      supplier_ref: part[:supplier_ref],
      balanced: @lots.reconcile(sku)[:balanced]
    }
  end

  def bucket_for(sku, today)
    expiry = @lots.earliest_expiry(sku)
    return "empty" if expiry.nil?

    DateRules.expiry_bucket(expiry, today)
  end

  def board(today)
    @catalog.all.map { |part| position(part[:sku], today) }
  end

  def attention(today)
    board(today).select do |row|
      row[:on_hand] <= row[:reorder_point] ||
        %w[expired critical].include?(row[:expiry_bucket]) ||
        !row[:balanced]
    end
  end

  def zone_totals
    totals = Hash.new(0)
    @catalog.all.each { |part| totals[part[:zone]] += part[:on_hand] }
    totals
  end

  def coverage_days(sku, daily_demand)
    return nil unless daily_demand.positive?

    (@store.part(sku)[:on_hand].to_f / daily_demand).round(1)
  end

  def projected_available(sku)
    @store.part(sku)[:on_hand] + @suppliers.incoming_units(sku)
  end

  def shortfall_against(sku, required)
    [required - projected_available(sku), 0].max
  end
end

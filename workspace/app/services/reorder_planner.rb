# frozen_string_literal: true

# Reorder planning from on hand stock, incoming shipments, daily
# demand, and supplier lead times. Suggestions are advisory rows
# for the buyer desk, each with a promised arrival date.
class ReorderPlanner
  SAFETY_DAYS = 5

  def initialize(store)
    @store = store
    @catalog = PartCatalog.new(store)
    @suppliers = SupplierDirectory.new(store)
    @inventory = InventoryQuery.new(store)
  end

  def demand_for(sku)
    reserved = @store.orders.values
                     .select { |order| [0, 1].include?(order[:status_code]) }
                     .sum do |order|
      order[:lines].select { |line| line[:sku] == sku }
                   .sum { |line| line[:quantity] }
    end
    [reserved, 1].max
  end

  def reorder_point(sku, daily_demand)
    supplier = @suppliers.find(@store.part(sku)[:supplier_ref])
    lead = supplier ? supplier[:lead_days] : 7
    (daily_demand * (lead + SAFETY_DAYS)).ceil
  end

  def needs_reorder?(sku, daily_demand)
    projected = @inventory.projected_available(sku)
    projected <= reorder_point(sku, daily_demand) ||
      projected <= @store.part(sku).fetch(:reorder_point, 0)
  end

  def suggested_quantity(sku, daily_demand)
    target = reorder_point(sku, daily_demand) * 2
    [target - @inventory.projected_available(sku), 0].max
  end

  def suggestion(sku, today, daily_demand: nil)
    demand = daily_demand || (demand_for(sku) / 14.0)
    part = @store.part(sku)
    quantity = suggested_quantity(sku, demand)
    {
      sku: sku, supplier_ref: part[:supplier_ref],
      on_hand: part[:on_hand], incoming: @suppliers.incoming_units(sku),
      daily_demand: demand.round(3),
      reorder_point: reorder_point(sku, demand),
      suggested_quantity: quantity,
      estimated_cost_cents: quantity * part.fetch(:unit_cost_cents, 0),
      promised_on: part[:supplier_ref] ? DateRules.iso(@suppliers.promised_date(part[:supplier_ref], today)) : nil,
      needs_reorder: needs_reorder?(sku, demand)
    }
  end

  def plan(today)
    @catalog.all.map { |part| suggestion(part[:sku], today) }
            .select { |row| row[:needs_reorder] && row[:suggested_quantity].positive? }
            .sort_by { |row| row[:sku] }
  end

  def plan_cost_cents(today)
    plan(today).sum { |row| row[:estimated_cost_cents] }
  end

  def plan_cost_label(today)
    MoneyFormatter.format(plan_cost_cents(today))
  end

  def alert_messages(today, outbox)
    plan(today).map do |row|
      outbox.enqueue(
        "reorder", recipient: "buyer-desk",
        subject: "Reorder #{row[:sku]}",
        body: "Order #{row[:suggested_quantity]} units of #{row[:sku]} from #{row[:supplier_ref]}."
      )
    end
  end
end

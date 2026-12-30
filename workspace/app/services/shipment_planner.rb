# frozen_string_literal: true

# Outbound pick planning. Lines are grouped into zone waves, each
# wave ordered by earliest lot expiry so pickers clear short dated
# stock first, with a printable packing list per order.
class ShipmentPlanner
  def initialize(store)
    @store = store
    @lots = LotInventory.new(store)
    @helper = OrdersHelper.new
  end

  def pick_lines(order)
    order[:lines].map do |line|
      part = @store.part(line[:sku])
      preview = @lots.allocation_preview(line[:sku], line[:quantity])
      {
        sku: line[:sku], quantity: line[:quantity], zone: part[:zone],
        allocations: preview[:allocations], shortfall: preview[:shortfall],
        earliest_expiry: @lots.earliest_expiry(line[:sku])
      }
    end
  end

  def waves(order)
    grouped = pick_lines(order).group_by { |line| line[:zone] }
    grouped.keys.sort.map do |zone|
      lines = grouped[zone].sort_by { |line| line[:earliest_expiry].to_s }
      {
        zone: zone, lines: lines,
        units: lines.sum { |line| line[:quantity] },
        shortfall: lines.sum { |line| line[:shortfall] }
      }
    end
  end

  def plan(order_id)
    order = @store.order(order_id)
    order_waves = waves(order)
    {
      order_id: order_id, customer_ref: order[:customer_ref],
      waves: order_waves,
      total_units: order_waves.sum { |wave| wave[:units] },
      total_shortfall: order_waves.sum { |wave| wave[:shortfall] },
      ready: order_waves.all? { |wave| wave[:shortfall].zero? }
    }
  end

  def packing_list(order_id)
    order = @store.order(order_id)
    lines = order[:lines].map do |line|
      "#{line[:sku]} x #{line[:quantity]}"
    end
    total = MoneyFormatter.format(@helper.total_cents(order[:lines]), order[:currency])
    (["Packing list for order #{order_id}",
      "Customer #{order[:customer_ref]}"] + lines + ["Total #{total}"]).join("\n")
  end

  def ready_order_ids
    @store.orders.keys.sort.select { |id| plan(id)[:ready] }
  end

  def blocked_order_ids
    @store.orders.keys.sort.reject { |id| plan(id)[:ready] }
  end

  def zone_workload
    workload = Hash.new(0)
    @store.orders.each_value do |order|
      waves(order).each { |wave| workload[wave[:zone]] += wave[:units] }
    end
    workload
  end
end

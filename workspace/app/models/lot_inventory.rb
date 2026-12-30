# frozen_string_literal: true

# Lot level stock views: expiry buckets, earliest expiry ordering,
# and allocation previews used by planners before a reservation is
# placed through the orders flow.
class LotInventory
  def initialize(store)
    @store = store
  end

  def lots_for(sku)
    @store.part(sku)[:lots].sort_by { |lot| [lot[:expires_on].to_s, lot[:lot_id]] }
  end

  def available(sku)
    lots_for(sku).sum { |lot| lot[:quantity] }
  end

  def earliest_expiry(sku)
    lots_for(sku).reject { |lot| lot[:quantity].zero? }
                 .map { |lot| lot[:expires_on] }.min
  end

  def expiry_buckets(today)
    buckets = Hash.new(0)
    @store.parts.each_value do |part|
      part[:lots].each do |lot|
        buckets[DateRules.expiry_bucket(lot[:expires_on], today)] += lot[:quantity]
      end
    end
    buckets
  end

  def expiring_within(today, window_days)
    rows = []
    @store.parts.each_value do |part|
      part[:lots].each do |lot|
        next unless lot[:quantity].positive?
        next unless DateRules.expires_within?(lot[:expires_on], today, window_days)

        rows << {
          sku: part[:sku], lot_id: lot[:lot_id], quantity: lot[:quantity],
          expires_on: lot[:expires_on],
          days_left: DateRules.days_between(today, lot[:expires_on])
        }
      end
    end
    rows.sort_by { |row| [row[:expires_on], row[:sku]] }
  end

  def expired_lots(today)
    rows = []
    @store.parts.each_value do |part|
      part[:lots].each do |lot|
        next unless lot[:quantity].positive?
        next unless DateRules.days_between(today, lot[:expires_on]).negative?

        rows << { sku: part[:sku], lot_id: lot[:lot_id],
                  quantity: lot[:quantity], expires_on: lot[:expires_on] }
      end
    end
    rows.sort_by { |row| row[:expires_on] }
  end

  def allocation_preview(sku, quantity)
    remaining = quantity
    plan = []
    lots_for(sku).each do |lot|
      break if remaining.zero?

      taken = [lot[:quantity], remaining].min
      next unless taken.positive?

      plan << { sku: sku, lot_id: lot[:lot_id], quantity: taken,
                expires_on: lot[:expires_on] }
      remaining -= taken
    end
    { allocations: plan, shortfall: remaining, fulfilled: remaining.zero? }
  end

  def reconcile(sku)
    part = @store.part(sku)
    lot_total = available(sku)
    {
      sku: sku, on_hand: part[:on_hand], lot_total: lot_total,
      difference: part[:on_hand] - lot_total,
      balanced: part[:on_hand] == lot_total
    }
  end

  def reconcile_all
    @store.parts.keys.sort.map { |sku| reconcile(sku) }
  end

  def unbalanced_skus
    reconcile_all.reject { |row| row[:balanced] }.map { |row| row[:sku] }
  end
end

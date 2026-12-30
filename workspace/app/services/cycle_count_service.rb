# frozen_string_literal: true

# Cycle counting for warehouse zones. Counts are recorded against
# the book quantity, variances are graded, and small variances can
# be applied to the earliest lot with an audit entry.
class CycleCountService
  SMALL_VARIANCE = 2

  def initialize(store)
    @store = store
    @audit = AuditTrail.new(store)
  end

  def record_count(sku:, counted:, actor: "counter", zone: nil)
    errors = Validation.errors
    Validation.require_sku(errors, "sku", sku)
    Validation.require_non_negative_integer(errors, "counted", counted)
    errors.raise_if_any!
    part = @store.part(sku)
    entry = {
      id: @store.next_count_id, sku: sku, zone: zone || part[:zone],
      book_quantity: part[:on_hand], counted: counted,
      variance: counted - part[:on_hand], actor: actor, status: "recorded"
    }
    entry[:grade] = grade(entry[:variance])
    @store.cycle_counts << entry
    @audit.record("cycle_count", actor: actor, subject: sku,
                  details: { counted: counted, variance: entry[:variance] })
    entry
  end

  def grade(variance)
    return "exact" if variance.zero?
    return "small" if variance.abs <= SMALL_VARIANCE
    return "review" if variance.abs <= 10

    "investigate"
  end

  def apply_count(count_id, actor: "supervisor")
    entry = @store.cycle_counts.find { |row| row[:id] == count_id }
    raise KeyError, "unknown cycle count #{count_id}" if entry.nil?
    return entry if entry[:status] == "applied"
    if entry[:grade] == "investigate"
      raise ArgumentError, "variance needs investigation before applying"
    end

    @store.transaction do
      part = @store.part(entry[:sku])
      adjust_lots(part, entry[:variance])
      part[:on_hand] += entry[:variance]
      entry[:status] = "applied"
      @audit.record("cycle_count_applied", actor: actor, subject: entry[:sku],
                    details: { variance: entry[:variance] })
    end
    entry
  end

  def adjust_lots(part, variance)
    lots = part[:lots].sort_by { |lot| lot[:expires_on].to_s }
    if variance.positive?
      target = lots.first || { lot_id: "COUNT-ADJ", quantity: 0, expires_on: "2027-01-01" }
      part[:lots] << target if lots.empty?
      target[:quantity] += variance
      return
    end
    remaining = variance.abs
    lots.each do |lot|
      break if remaining.zero?

      taken = [lot[:quantity], remaining].min
      lot[:quantity] -= taken
      remaining -= taken
    end
    raise ArgumentError, "counted quantity below lot total" if remaining.positive?
  end

  def accuracy_rate
    return 1.0 if @store.cycle_counts.empty?

    exact = @store.cycle_counts.count { |row| row[:variance].zero? }
    (exact.to_f / @store.cycle_counts.size).round(4)
  end

  def open_variances
    @store.cycle_counts.select { |row| row[:status] == "recorded" && !row[:variance].zero? }
  end

  def counts_for_zone(zone)
    @store.cycle_counts.select { |row| row[:zone] == zone }
  end

  def summary
    {
      "counts" => @store.cycle_counts.size,
      "open_variances" => open_variances.size,
      "accuracy_rate" => accuracy_rate
    }
  end
end

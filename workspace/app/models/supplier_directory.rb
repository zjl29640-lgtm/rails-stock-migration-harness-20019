# frozen_string_literal: true

# Supplier records with lead times and delivery reliability, used by
# reorder planning and receiving to promise arrival dates.
class SupplierDirectory
  def initialize(store)
    @store = store
  end

  def all
    @store.suppliers.values.sort_by { |row| row[:ref] }
  end

  def find(ref)
    @store.suppliers[ref]
  end

  def fetch(ref)
    @store.suppliers.fetch(ref)
  end

  def lead_days(ref)
    fetch(ref).fetch(:lead_days, 7)
  end

  def reliability(ref)
    fetch(ref).fetch(:reliability_permille, 900) / 1000.0
  end

  def promised_date(ref, order_date)
    DateRules.promise_date(order_date, lead_days(ref))
  end

  def fastest
    all.min_by { |row| [row[:lead_days], row[:ref]] }
  end

  def most_reliable
    all.max_by { |row| [row[:reliability_permille], row[:ref]] }
  end

  def ranked
    all.sort_by { |row| [-row[:reliability_permille], row[:lead_days], row[:ref]] }
  end

  def score(ref)
    row = fetch(ref)
    speed = [30 - row[:lead_days], 0].max
    (row[:reliability_permille] / 10) + speed
  end

  def parts_supplied(ref)
    PartCatalog.new(@store).by_supplier(ref).map { |part| part[:sku] }
  end

  def open_shipments(ref = nil)
    rows = @store.shipments.values.select { |row| row[:status] == "in_transit" }
    rows = rows.select { |row| row[:supplier_ref] == ref } if ref
    rows.sort_by { |row| [row[:expected_on].to_s, row[:id].to_s] }
  end

  def incoming_units(sku)
    open_shipments.select { |row| row[:sku] == sku }
                  .sum { |row| row[:quantity] - row.fetch(:received_quantity, 0) }
  end

  def summary
    all.map do |row|
      {
        "ref" => row[:ref], "name" => row[:name],
        "lead_days" => row[:lead_days], "score" => score(row[:ref]),
        "skus" => parts_supplied(row[:ref]),
        "open_shipments" => open_shipments(row[:ref]).size
      }
    end
  end
end

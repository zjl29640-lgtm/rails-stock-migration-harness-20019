# frozen_string_literal: true

# Read side of the parts catalog: search, zone filtering, sorting,
# and paged listings for the warehouse screens and partner feed.
class PartCatalog
  SORT_KEYS = %w[sku name on_hand zone].freeze

  def initialize(store)
    @store = store
  end

  def all
    @store.parts.values.sort_by { |part| part[:sku] }
  end

  def find(sku)
    @store.parts[sku]
  end

  def search(term)
    needle = term.to_s.strip.downcase
    return all if needle.empty?

    all.select do |part|
      part[:sku].downcase.include?(needle) ||
        part[:name].downcase.include?(needle) ||
        part[:zone].to_s.downcase == needle
    end
  end

  def in_zone(zone)
    all.select { |part| part[:zone] == zone }
  end

  def zones
    all.map { |part| part[:zone] }.compact.uniq.sort
  end

  def by_supplier(supplier_ref)
    all.select { |part| part[:supplier_ref] == supplier_ref }
  end

  def low_stock
    all.select { |part| part[:on_hand] <= part.fetch(:reorder_point, 0) }
  end

  def out_of_stock
    all.select { |part| part[:on_hand].zero? }
  end

  def sorted(rows, key)
    field = SORT_KEYS.include?(key.to_s) ? key.to_s.to_sym : :sku
    rows.sort_by { |part| [part[field].to_s, part[:sku]] }
  end

  def listing(term: nil, zone: nil, sort: "sku", page: 1, per_page: 25)
    rows = term ? search(term) : all
    rows = rows.select { |part| part[:zone] == zone } if zone
    Pagination.paginate(sorted(rows, sort), page: page, per_page: per_page)
  end

  def total_units
    all.sum { |part| part[:on_hand] }
  end

  def total_lots
    all.sum { |part| part[:lots].size }
  end

  def valuation_cents
    all.sum { |part| part[:on_hand] * part.fetch(:unit_cost_cents, 0) }
  end

  def summary
    {
      "skus" => all.size, "units" => total_units, "lots" => total_lots,
      "zones" => zones, "low_stock_skus" => low_stock.map { |part| part[:sku] },
      "valuation" => MoneyFormatter.format(valuation_cents)
    }
  end
end

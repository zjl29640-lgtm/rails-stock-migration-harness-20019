# frozen_string_literal: true

# Filtered order listings for the operations desk. Totals come from
# the shared helper so listings match the order page figures.
class OrderQuery
  def initialize(store, helper = OrdersHelper.new)
    @store = store
    @helper = helper
  end

  def all
    @store.orders.values.sort_by { |order| order[:id] }
  end

  def by_status_code(code)
    all.select { |order| order[:status_code] == code }
  end

  def by_status_name(name)
    all.select { |order| order[:status] == name }
  end

  def by_customer(customer_ref)
    all.select { |order| order[:customer_ref] == customer_ref }
  end

  def customers
    all.map { |order| order[:customer_ref] }.uniq.sort
  end

  def containing_sku(sku)
    all.select do |order|
      order[:lines].any? { |line| line[:sku] == sku }
    end
  end

  def with_total_at_least(cents)
    all.select { |order| @helper.total_cents(order[:lines]) >= cents }
  end

  def search(term)
    needle = term.to_s.strip.downcase
    return all if needle.empty?

    all.select do |order|
      order[:customer_ref].downcase.include?(needle) ||
        order[:id].to_s == needle ||
        order[:lines].any? { |line| line[:sku].downcase.include?(needle) }
    end
  end

  def listing(term: nil, status_code: nil, page: 1, per_page: 25)
    rows = term ? search(term) : all
    rows = rows.select { |order| order[:status_code] == status_code } if status_code
    Pagination.paginate(rows, page: page, per_page: per_page)
  end

  def status_code_counts
    counts = Hash.new(0)
    all.each { |order| counts[order[:status_code]] += 1 }
    counts
  end

  def revenue_cents(orders = all)
    orders.sum { |order| @helper.total_cents(order[:lines]) }
  end

  def average_order_cents
    MoneyFormatter.average_cents(
      all.map { |order| { total_cents: @helper.total_cents(order[:lines]) } }
    )
  end

  def largest_order
    all.max_by { |order| @helper.total_cents(order[:lines]) }
  end
end

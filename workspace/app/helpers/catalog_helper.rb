# frozen_string_literal: true

# Presentation helpers for catalog and stock board pages.
class CatalogHelper
  def stock_badge(part)
    return "out of stock" if part[:on_hand].zero?
    return "low stock" if part[:on_hand] <= part.fetch(:reorder_point, 0)

    "in stock"
  end

  def expiry_label(expires_on, today)
    return "no lots" if expires_on.nil?

    days = DateRules.days_between(today, expires_on)
    return "expired #{days.abs} days ago" if days.negative?
    return "expires today" if days.zero?
    return "expires in #{days} days" if days <= 90

    "expires #{expires_on}"
  end

  def valuation_label(part, currency = "EUR")
    MoneyFormatter.format(part[:on_hand] * part.fetch(:unit_cost_cents, 0), currency)
  end

  def lot_summary(part)
    lots = part[:lots].reject { |lot| lot[:quantity].zero? }
    return "no open lots" if lots.empty?

    earliest = lots.min_by { |lot| lot[:expires_on] }
    "#{lots.size} open lots, earliest #{earliest[:lot_id]} on #{earliest[:expires_on]}"
  end

  def zone_label(part)
    "Zone #{part[:zone] || 'unassigned'}"
  end

  def part_row_html(part, today)
    "<tr><td>#{part[:sku]}</td><td>#{part[:name]}</td>" \
      "<td>#{zone_label(part)}</td><td>#{part[:on_hand]}</td>" \
      "<td>#{stock_badge(part)}</td>" \
      "<td>#{expiry_label(earliest_expiry(part), today)}</td>" \
      "<td>#{valuation_label(part)}</td></tr>"
  end

  def earliest_expiry(part)
    part[:lots].reject { |lot| lot[:quantity].zero? }
               .map { |lot| lot[:expires_on] }.min
  end

  def catalog_table_html(parts, today)
    rows = parts.map { |part| part_row_html(part, today) }.join
    "<table class=\"catalog\"><tbody>#{rows}</tbody></table>"
  end
end

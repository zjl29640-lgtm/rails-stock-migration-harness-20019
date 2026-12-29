# frozen_string_literal: true

# HTML presentation helpers. The discount and tax rule below is a
# second copy of the controller logic and must be unified by the
# candidate refactor without changing the rendered total.
class OrdersHelper
  def formatted_total(order)
    cents = total_cents(order[:lines])
    format("%s %d.%02d", order[:currency], cents / 100, cents % 100)
  end

  def status_label(order)
    order[:status] || "code-#{order[:status_code]}"
  end

  def total_cents(lines)
    subtotal = lines.sum { |line| line[:quantity] * line[:unit_price_cents] }
    discount = if subtotal >= 100_000
                 subtotal * 10 / 100
               elsif subtotal >= 50_000
                 subtotal * 5 / 100
               else
                 0
               end
    taxable = subtotal - discount
    taxable + ((taxable * 8) + 50) / 100
  end
end

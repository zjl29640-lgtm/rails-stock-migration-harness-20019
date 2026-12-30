# frozen_string_literal: true

# JSON contract for the depot partner API. Field names are frozen
# by external consumers, and the total uses the discount and tax
# rule carried in this serializer.
class OrderSerializer
  def initialize(store)
    @store = store
  end

  def as_json(order)
    {
      "id" => order[:id],
      "status_code" => order[:status_code],
      "total_cents" => total_cents(order[:lines]),
      "currency" => order[:currency],
      "lines" => order[:lines].map do |line|
        { "sku" => line[:sku], "quantity" => line[:quantity],
          "unit_price_cents" => line[:unit_price_cents] }
      end
    }
  end

  private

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

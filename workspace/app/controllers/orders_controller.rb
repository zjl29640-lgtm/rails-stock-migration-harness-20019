# frozen_string_literal: true

# Legacy monolith controller. Pricing, stock decrement, and status
# changes all live here; the discount rule is copied into the helper
# and the serializer as well. Refactor target for the candidate task.
class OrdersController
  def initialize(store)
    @store = store
  end

  def create_reservation(order_id:, idempotency_key: nil)
    order = @store.order(order_id)
    allocations = []
    order[:lines].each do |line|
      remaining = line[:quantity]
      @store.part(line[:sku])[:lots].each do |lot|
        break if remaining.zero?

        taken = [lot[:quantity], remaining].min
        lot[:quantity] -= taken
        remaining -= taken
        allocations << { sku: line[:sku], lot_id: lot[:lot_id], quantity: taken } if taken.positive?
      end
      raise "insufficient stock for #{line[:sku]}" if remaining.positive?
    end
    decrement_stock_callback(order)
    reservation_id = @store.next_reservation_id
    @store.reservations[reservation_id] = {
      id: reservation_id, order_id: order_id, status: "reserved",
      allocations: allocations, idempotency_key: idempotency_key
    }
    order[:status_code] = 1
    order[:total_cents] = legacy_total_cents(order[:lines])
    { ok: true, reservation_id: reservation_id, order_id: order_id,
      status_code: order[:status_code], total_cents: order[:total_cents] }
  end

  def cancel_reservation(reservation_id:)
    reservation = @store.reservations.fetch(reservation_id)
    reservation[:allocations].each do |alloc|
      lot = @store.part(alloc[:sku])[:lots].find { |row| row[:lot_id] == alloc[:lot_id] }
      lot[:quantity] += alloc[:quantity]
      @store.part(alloc[:sku])[:on_hand] += alloc[:quantity]
    end
    reservation[:status] = "cancelled"
    order = @store.order(reservation[:order_id])
    order[:status_code] = 3
    { ok: true, reservation_id: reservation_id, status_code: 3 }
  end

  def show_json(order_id)
    OrderSerializer.new(@store).as_json(@store.order(order_id))
  end

  def show_html(order_id)
    order = @store.order(order_id)
    helper = OrdersHelper.new
    "<section class=\"order\"><h1>Order #{order[:id]}</h1>" \
      "<p class=\"status\">#{helper.status_label(order)}</p>" \
      "<p class=\"total\">#{helper.formatted_total(order)}</p></section>"
  end

  private

  def decrement_stock_callback(order)
    order[:lines].each do |line|
      @store.part(line[:sku])[:on_hand] -= line[:quantity]
    end
  end

  def legacy_total_cents(lines)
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

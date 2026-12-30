# frozen_string_literal: true

require_relative "test_helper"

test "reservation service exists as the stock owner" do
  assert defined?(ReservationService), "ReservationService is not defined"
end

test "reservation allocates earliest expiry lot first" do
  store = fresh_store
  AddNamedStatusToOrders.up(store)
  result = OrdersController.new(store).create_reservation(
    order_id: 101, idempotency_key: "alloc-1"
  )
  allocs = store.reservations[result[:reservation_id]][:allocations]
  assert_equal "reserved", result[:status]
  assert_equal 44_496, result[:total_cents]
  assert_equal 4, store.lot_quantity("PUMP-40", "L-A")
  assert_equal 8, store.lot_quantity("PUMP-40", "L-B")
  assert_equal 12, store.stock_on_hand("PUMP-40")
  assert allocs.any? { |row| row[:sku] == "PUMP-40" && row[:lot_id] == "L-A" && row[:quantity] == 2 }
  assert_equal "reserved", store.order(101)[:status]
  assert_equal 1, store.order(101)[:status_code]
end

test "idempotent replay returns original and moves no stock" do
  store = fresh_store
  AddNamedStatusToOrders.up(store)
  controller = OrdersController.new(store)
  first = controller.create_reservation(order_id: 101, idempotency_key: "retry-7")
  second = controller.create_reservation(order_id: 101, idempotency_key: "retry-7")
  assert_equal first[:reservation_id], second[:reservation_id]
  assert_equal 12, store.stock_on_hand("PUMP-40")
  assert_equal 2, store.stock_on_hand("SEAL-KIT")
  assert_equal 1, store.reservations.size
end

test "different idempotency keys create separate reservations" do
  store = fresh_store
  AddNamedStatusToOrders.up(store)
  controller = OrdersController.new(store)
  first = controller.create_reservation(order_id: 106, idempotency_key: "key-a")
  second = controller.create_reservation(order_id: 106, idempotency_key: "key-b")
  refute first[:reservation_id] == second[:reservation_id]
  assert_equal 34, store.stock_on_hand("HOSE-25")
end

test "insufficient stock failure is atomic" do
  store = fresh_store
  AddNamedStatusToOrders.up(store)
  store.order(101)[:lines] = order_lines(["PUMP-40", 2, 18_500], ["SEAL-KIT", 99, 4200])
  assert_raises(StandardError) do
    OrdersController.new(store).create_reservation(
      order_id: 101, idempotency_key: "too-big"
    )
  end
  assert_equal 14, store.stock_on_hand("PUMP-40")
  assert_equal 6, store.lot_quantity("PUMP-40", "L-A")
  assert store.reservations.empty?
  assert_equal "pending", store.order(101)[:status]
end

test "cancel releases stock exactly once" do
  store = fresh_store
  AddNamedStatusToOrders.up(store)
  controller = OrdersController.new(store)
  result = controller.create_reservation(order_id: 101, idempotency_key: "cancel-1")
  controller.cancel_reservation(reservation_id: result[:reservation_id])
  assert_equal 14, store.stock_on_hand("PUMP-40")
  second = controller.cancel_reservation(reservation_id: result[:reservation_id])
  assert_equal 14, store.stock_on_hand("PUMP-40")
  assert_equal 6, store.lot_quantity("PUMP-40", "L-A")
  assert_equal 3, store.stock_on_hand("SEAL-KIT")
  assert_equal "cancelled", store.order(101)[:status]
  assert_equal "cancelled", second[:status]
end

test "application facade records audit and cache invalidation" do
  app = fresh_app
  AddNamedStatusToOrders.up(app.store)
  app.warm_cache
  result = app.create_reservation(order_id: 101, idempotency_key: "facade-1")
  assert_equal "reserved", result[:status]
  assert app.audit.verify_chain
  assert_equal 1, app.audit.by_type("reservation_created").size
  cached = app.cache.stock_position("PUMP-40")
  assert_equal 12, cached["on_hand"]
end

exit DepotTest.run if __FILE__ == $PROGRAM_NAME

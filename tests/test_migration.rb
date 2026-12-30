# frozen_string_literal: true

require_relative "test_helper"

test "named status mapping exists" do
  assert defined?(OrderStatus), "OrderStatus is not defined"
  assert_equal "pending", OrderStatus.name_for(0)
  assert_equal "reserved", OrderStatus.name_for(1)
  assert_equal "fulfilled", OrderStatus.name_for(2)
  assert_equal "cancelled", OrderStatus.name_for(3)
  assert_equal nil, OrderStatus.name_for(9)
  assert_equal 1, OrderStatus.code_for("reserved")
end

test "migration backfills named states and quarantines code 9" do
  store = fresh_store
  report = AddNamedStatusToOrders.up(store)
  assert_equal "pending", store.order(101)[:status]
  assert_equal "reserved", store.order(102)[:status]
  assert_equal "fulfilled", store.order(103)[:status]
  assert_equal "cancelled", store.order(104)[:status]
  assert_equal "pending", store.order(106)[:status]
  assert_equal "quarantined", store.order(105)[:status]
  assert_equal 9, store.order(105)[:status_code]
  assert_equal 5, report[:migrated]
  assert_equal [105], report[:quarantined]
end

test "migration reports stored total mismatch without rewriting" do
  store = fresh_store
  report = AddNamedStatusToOrders.up(store)
  assert_equal [102], report[:total_mismatches]
  assert_equal 63_000, store.order(102)[:total_cents]
end

test "migration rollback restores codes and keeps new reservations" do
  store = fresh_store
  AddNamedStatusToOrders.up(store)
  result = OrdersController.new(store).create_reservation(
    order_id: 101, idempotency_key: "rollback-probe"
  )
  report = AddNamedStatusToOrders.down(store)
  assert_equal 5, report[:restored]
  assert_equal [105], report[:quarantined]
  assert_equal 1, store.order(101)[:status_code]
  assert_equal 9, store.order(105)[:status_code]
  assert store.reservations.key?(result[:reservation_id])
  assert_equal 12, store.stock_on_hand("PUMP-40")
end

test "migration up is repeatable" do
  store = fresh_store
  AddNamedStatusToOrders.up(store)
  report = AddNamedStatusToOrders.up(store)
  assert_equal "pending", store.order(101)[:status]
  assert_equal [105], report[:quarantined]
end

exit DepotTest.run if __FILE__ == $PROGRAM_NAME

# frozen_string_literal: true

require_relative "test_helper"

test "pricing policy exists as the single money owner" do
  assert defined?(PricingPolicy), "PricingPolicy is not defined"
  assert PricingPolicy.respond_to?(:total_cents)
end

test "pricing below discount tier" do
  assert_equal 44_496,
               PricingPolicy.total_cents(order_lines(["PUMP-40", 2, 18_500], ["SEAL-KIT", 1, 4200]))
end

test "pricing five percent tier" do
  assert_equal 63_612, PricingPolicy.total_cents(order_lines(["VALVE-9", 10, 6200]))
end

test "pricing ten percent tier" do
  assert_equal 116_640, PricingPolicy.total_cents(order_lines(["PUMP-40", 6, 20_000]))
end

test "pricing tax rounds half up" do
  assert_equal 675, PricingPolicy.total_cents(order_lines(["SEAL-KIT", 1, 625]))
  assert_equal 681, PricingPolicy.total_cents(order_lines(["SEAL-KIT", 1, 631]))
end

test "pricing discount floors to whole cents" do
  assert_equal 51_301, PricingPolicy.total_cents(order_lines(["VALVE-9", 1, 50_001]))
end

test "pricing tier boundaries are inclusive" do
  assert_equal 51_300, PricingPolicy.total_cents(order_lines(["VALVE-9", 1, 50_000]))
  assert_equal 97_200, PricingPolicy.total_cents(order_lines(["VALVE-9", 1, 100_000]))
  assert_equal 53_999, PricingPolicy.total_cents(order_lines(["VALVE-9", 1, 49_999]))
end

test "helper serializer and policy totals agree" do
  store = fresh_store
  order = store.order(102)
  assert_equal 63_612, OrdersHelper.new.total_cents(order[:lines])
  assert_equal 63_612, OrderSerializer.new(store).as_json(order)["total_cents"]
  assert_equal 63_612, PricingPolicy.total_cents(order[:lines])
end

test "money formatter renders and parses cents" do
  assert_equal "EUR 636.12", MoneyFormatter.format(63_612)
  assert_equal "EUR 1,234.56", MoneyFormatter.format(123_456)
  assert_equal "-EUR 2.50", MoneyFormatter.format(-250)
  assert_equal 63_612, MoneyFormatter.parse("EUR 636.12")
  assert_equal [34, 33, 33], MoneyFormatter.split_evenly(100, 3)
end

exit DepotTest.run if __FILE__ == $PROGRAM_NAME

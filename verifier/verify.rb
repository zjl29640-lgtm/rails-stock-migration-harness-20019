# frozen_string_literal: true

# Independent behaviour verifier. Boots the candidate workspace on
# the deterministic fixture and checks the acceptance clauses from
# instruction.md. Prints one line per check, exits 0 only when all
# checks pass.

ROOT = File.expand_path("..", __dir__)
WS = File.join(ROOT, "workspace")

%w[
  app/models/depot_store.rb
  app/models/order_status.rb
  app/services/pricing_policy.rb
  app/queries/stock_position_query.rb
  app/services/reservation_service.rb
  app/helpers/orders_helper.rb
  app/serializers/order_serializer.rb
  app/controllers/orders_controller.rb
  config/routes.rb
  db/migrate/20260101000001_add_named_status_to_orders.rb
].each do |rel|
  path = File.join(WS, rel)
  require path if File.file?(path)
end

$checks = 0
$failures = []

def check(clause, name)
  $checks += 1
  result = yield
  if result
    puts "PASS #{clause} #{name}"
  else
    $failures << "#{clause} #{name}"
    puts "FAIL #{clause} #{name}"
  end
rescue StandardError => e
  $failures << "#{clause} #{name} (#{e.class}: #{e.message})"
  puts "FAIL #{clause} #{name} (#{e.class}: #{e.message})"
end

def fresh_store
  DepotStore.from_fixture(File.join(ROOT, "fixtures", "legacy_orders.json"))
end

def lines(*rows)
  rows.map { |sku, qty, price| { sku: sku, quantity: qty, unit_price_cents: price } }
end

# AC1 package completeness
check("AC1", "instruction and workspace present") do
  File.file?(File.join(ROOT, "instruction.md")) &&
    File.file?(File.join(WS, "app/controllers/orders_controller.rb")) &&
    File.file?(File.join(ROOT, "fixtures/legacy_orders.json"))
end
check("AC1", "extracted PricingPolicy and ReservationService exist") do
  defined?(PricingPolicy) && defined?(ReservationService)
end

# AC2 deterministic environment
check("AC2", "seed loads identical stock and totals twice") do
  a = fresh_store
  b = fresh_store
  a.stock_on_hand("PUMP-40") == 14 && b.stock_on_hand("PUMP-40") == 14 &&
    a.order(101)[:total_cents] == b.order(101)[:total_cents]
end
check("AC2", "routes keep the four public endpoints") do
  DepotRoutes.paths == ["GET /orders/:id", "GET /api/orders/:id",
                        "POST /orders/:id/reservations",
                        "DELETE /reservations/:id"]
end

# AC3 pricing policy
check("AC3", "pricing below discount tier") do
  PricingPolicy.total_cents(lines(["PUMP-40", 2, 18_500], ["SEAL-KIT", 1, 4200])) == 44_496
end
check("AC3", "pricing five percent tier") do
  PricingPolicy.total_cents(lines(["VALVE-9", 10, 6200])) == 63_612
end
check("AC3", "pricing ten percent tier") do
  # subtotal 120000, discount 12000, taxable 108000, tax 8640
  PricingPolicy.total_cents(lines(["PUMP-40", 6, 20_000])) == 116_640
end
check("AC3", "pricing tax rounds half up") do
  # subtotal 625, tax 50 exactly; subtotal 631, tax 50.48 rounds to 50
  PricingPolicy.total_cents(lines(["SEAL-KIT", 1, 625])) == 675 &&
    PricingPolicy.total_cents(lines(["SEAL-KIT", 1, 631])) == 681
end
check("AC3", "pricing discount floors to whole cents") do
  # subtotal 50001, discount floor(2500.05)=2500, taxable 47501,
  # tax round(3800.08)=3800
  PricingPolicy.total_cents(lines(["VALVE-9", 1, 50_001])) == 51_301
end

# AC3 migration
check("AC3", "migration backfills named states and quarantines code 9") do
  store = fresh_store
  report = AddNamedStatusToOrders.up(store)
  store.order(101)[:status] == "pending" &&
    store.order(102)[:status] == "reserved" &&
    store.order(103)[:status] == "fulfilled" &&
    store.order(104)[:status] == "cancelled" &&
    store.order(105)[:status] == "quarantined" &&
    store.order(105)[:status_code] == 9 &&
    report[:migrated] == 4 && report[:quarantined] == [105]
end
check("AC3", "migration reports stored total mismatch without rewriting") do
  store = fresh_store
  report = AddNamedStatusToOrders.up(store)
  report[:total_mismatches] == [102] && store.order(102)[:total_cents] == 63_000
end
check("AC3", "migration rollback restores codes and keeps new reservations") do
  store = fresh_store
  AddNamedStatusToOrders.up(store)
  result = OrdersController.new(store).create_reservation(
    order_id: 101, idempotency_key: "rollback-probe"
  )
  report = AddNamedStatusToOrders.down(store)
  report[:restored] == 4 && report[:quarantined] == [105] &&
    store.order(101)[:status_code] == 1 &&
    store.order(105)[:status_code] == 9 &&
    store.reservations.key?(result[:reservation_id]) &&
    store.stock_on_hand("PUMP-40") == 12
end

# AC3 reservation behaviour
check("AC3", "reservation allocates earliest expiry lot first") do
  store = fresh_store
  AddNamedStatusToOrders.up(store)
  result = OrdersController.new(store).create_reservation(
    order_id: 101, idempotency_key: "alloc-1"
  )
  allocs = store.reservations[result[:reservation_id]][:allocations]
  result[:status] == "reserved" && result[:total_cents] == 44_496 &&
    store.lot_quantity("PUMP-40", "L-A") == 4 &&
    store.lot_quantity("PUMP-40", "L-B") == 8 &&
    store.stock_on_hand("PUMP-40") == 12 &&
    allocs.any? { |a| a[:sku] == "PUMP-40" && a[:lot_id] == "L-A" && a[:quantity] == 2 }
end
check("AC3", "idempotent replay returns original and moves no stock") do
  store = fresh_store
  AddNamedStatusToOrders.up(store)
  controller = OrdersController.new(store)
  first = controller.create_reservation(order_id: 101, idempotency_key: "retry-7")
  second = controller.create_reservation(order_id: 101, idempotency_key: "retry-7")
  first[:reservation_id] == second[:reservation_id] &&
    store.stock_on_hand("PUMP-40") == 12 &&
    store.stock_on_hand("SEAL-KIT") == 2 &&
    store.reservations.size == 1
end
check("AC3", "insufficient stock failure is atomic") do
  store = fresh_store
  AddNamedStatusToOrders.up(store)
  store.order(101)[:lines] = lines(["PUMP-40", 2, 18_500], ["SEAL-KIT", 99, 4200])
  begin
    OrdersController.new(store).create_reservation(
      order_id: 101, idempotency_key: "too-big"
    )
    false
  rescue StandardError
    store.stock_on_hand("PUMP-40") == 14 &&
      store.lot_quantity("PUMP-40", "L-A") == 6 &&
      store.reservations.empty? &&
      store.order(101)[:status] == "pending"
  end
end
check("AC3", "cancel releases stock exactly once") do
  store = fresh_store
  AddNamedStatusToOrders.up(store)
  controller = OrdersController.new(store)
  result = controller.create_reservation(order_id: 101, idempotency_key: "cancel-1")
  controller.cancel_reservation(reservation_id: result[:reservation_id])
  mid = store.stock_on_hand("PUMP-40")
  controller.cancel_reservation(reservation_id: result[:reservation_id])
  mid == 14 && store.stock_on_hand("PUMP-40") == 14 &&
    store.lot_quantity("PUMP-40", "L-A") == 6 &&
    store.order(101)[:status] == "cancelled"
end

# AC3 public contract
check("AC3", "json keeps frozen fields and gains named status") do
  store = fresh_store
  AddNamedStatusToOrders.up(store)
  json = OrdersController.new(store).show_json(101)
  json.keys.sort == %w[currency id lines status status_code total_cents] &&
    json["status"] == "pending" && json["status_code"] == 0 &&
    json["total_cents"] == 44_496 && json["currency"] == "EUR" &&
    json["lines"].first == { "sku" => "PUMP-40", "quantity" => 2,
                             "unit_price_cents" => 18_500 }
end
check("AC3", "html shows named status and same total as json") do
  store = fresh_store
  AddNamedStatusToOrders.up(store)
  html = OrdersController.new(store).show_html(102)
  html.include?("reserved") && html.include?("EUR 636.12")
end
check("AC3", "helper serializer and policy totals agree") do
  store = fresh_store
  order = store.order(102)
  OrdersHelper.new.total_cents(order[:lines]) == 63_612 &&
    OrderSerializer.new(store).as_json(order)["total_cents"] == 63_612 &&
    PricingPolicy.total_cents(order[:lines]) == 63_612
end

# AC5 provenance surface
check("AC5", "license and provenance grant present") do
  license = File.read(File.join(ROOT, "LICENSE"))
  licensing = File.read(File.join(ROOT, "LICENSING.md"))
  license.include?("MIT License") &&
    license.include?("Permission is hereby granted") &&
    licensing.include?("AI model training and") &&
    licensing.include?("SPDX")
end
check("AC5", "no copyleft dependency declared") do
  gemfile = File.read(File.join(WS, "Gemfile"))
  dockerfile = File.read(File.join(ROOT, "Dockerfile"))
  !gemfile.match?(/^\s*gem\s/) && dockerfile.include?("ruby:3.3.6-slim-bookworm")
end

puts "verify: #{$checks - $failures.size}/#{$checks} checks passed"
if $failures.empty?
  puts "verify: PASS"
  exit 0
else
  puts "verify: FAIL (#{$failures.size} failing)"
  exit 1
end

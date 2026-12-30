# frozen_string_literal: true

# Independent behaviour verifier. Boots the candidate workspace on
# the deterministic fixture and checks the acceptance clauses from
# instruction.md, including the operations modules and, when
# REQUIRE_LIVE_INFRA is set, the Postgres, Redis, and api services.
# Prints one line per check, exits 0 only when all checks pass.

ROOT = File.expand_path("..", __dir__)
require File.join(ROOT, "workspace", "app", "boot")
require "json"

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

check("AC1", "instruction and workspace present") do
  File.file?(File.join(ROOT, "instruction.md")) &&
    File.file?(File.join(ROOT, "workspace/app/controllers/orders_controller.rb")) &&
    File.file?(File.join(ROOT, "fixtures/legacy_orders.json"))
end
check("AC1", "extracted PricingPolicy and ReservationService exist") do
  defined?(PricingPolicy) && defined?(ReservationService) && defined?(OrderStatus)
end
check("AC1", "operations modules are wired through the facade") do
  app = DepotApplication.boot(ROOT, {})
  board = app.daily_board
  board["catalog"]["skus"] == 5 && board["orders"]["orders"] == 6 &&
    board["audit"]["chain_valid"]
end

check("AC2", "seed loads identical stock and totals twice") do
  a = fresh_store
  b = fresh_store
  a.stock_on_hand("PUMP-40") == 14 && b.stock_on_hand("PUMP-40") == 14 &&
    a.order(101)[:total_cents] == b.order(101)[:total_cents]
end
check("AC2", "routes keep the four public endpoints") do
  DepotRoutes.order_paths == ["GET /orders/:id", "GET /api/orders/:id",
                              "POST /orders/:id/reservations",
                              "DELETE /reservations/:id"]
end
check("AC2", "drivers pinned in gemfile and lockfile") do
  gemfile = File.read(File.join(ROOT, "workspace/Gemfile"))
  lock = File.read(File.join(ROOT, "workspace/Gemfile.lock"))
  %w[pg redis puma rack].all? { |name| gemfile.include?(%(gem "#{name}")) } &&
    %w[pg redis redis-client connection_pool puma nio4r rack rack-test]
      .all? { |name| lock.include?("    #{name} (") }
end
check("AC2", "compose wires db cache api and verify internally") do
  compose = File.read(File.join(ROOT, "docker-compose.yml"))
  compose.include?("postgres:16.4-alpine") &&
    compose.include?("redis:7.2-alpine") &&
    compose.include?("internal: true") &&
    !compose.include?("network_mode: none")
end

check("AC3", "pricing below discount tier") do
  PricingPolicy.total_cents(lines(["PUMP-40", 2, 18_500], ["SEAL-KIT", 1, 4200])) == 44_496
end
check("AC3", "pricing five percent tier") do
  PricingPolicy.total_cents(lines(["VALVE-9", 10, 6200])) == 63_612
end
check("AC3", "pricing ten percent tier") do
  PricingPolicy.total_cents(lines(["PUMP-40", 6, 20_000])) == 116_640
end
check("AC3", "pricing tax rounds half up") do
  PricingPolicy.total_cents(lines(["SEAL-KIT", 1, 625])) == 675 &&
    PricingPolicy.total_cents(lines(["SEAL-KIT", 1, 631])) == 681
end
check("AC3", "pricing discount floors to whole cents") do
  PricingPolicy.total_cents(lines(["VALVE-9", 1, 50_001])) == 51_301
end

check("AC3", "migration backfills named states and quarantines code 9") do
  store = fresh_store
  report = AddNamedStatusToOrders.up(store)
  store.order(101)[:status] == "pending" &&
    store.order(102)[:status] == "reserved" &&
    store.order(103)[:status] == "fulfilled" &&
    store.order(104)[:status] == "cancelled" &&
    store.order(106)[:status] == "pending" &&
    store.order(105)[:status] == "quarantined" &&
    store.order(105)[:status_code] == 9 &&
    report[:migrated] == 5 && report[:quarantined] == [105]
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
  report[:restored] == 5 && report[:quarantined] == [105] &&
    store.order(101)[:status_code] == 1 &&
    store.order(105)[:status_code] == 9 &&
    store.reservations.key?(result[:reservation_id]) &&
    store.stock_on_hand("PUMP-40") == 12
end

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
    allocs.any? { |row| row[:sku] == "PUMP-40" && row[:lot_id] == "L-A" && row[:quantity] == 2 }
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

check("AC3", "receiving cycle count returns and audit flows") do
  store = fresh_store
  ReceivingService.new(store).receive(
    shipment_id: "SHP-201", lot_id: "L-H", quantity: 12,
    expires_on: "2026-08-01"
  )
  counts = CycleCountService.new(store)
  entry = counts.record_count(sku: "VALVE-9", counted: 19)
  counts.apply_count(entry[:id])
  ReturnsService.new(store).inspect_return(302)
  store.stock_on_hand("SEAL-KIT") == 15 &&
    store.stock_on_hand("VALVE-9") == 19 &&
    AuditTrail.new(store).verify_chain
end
check("AC3", "catalog reports and shipment planning reconcile") do
  app = DepotApplication.boot(ROOT, {})
  board = app.daily_board
  board["reconciliation"]["unbalanced_skus"] == [] &&
    ShipmentPlanner.new(app.store).plan(101)[:ready] &&
    PartCatalog.new(app.store).total_units == 88
end

if ENV["REQUIRE_LIVE_INFRA"] == "1"
  check("AC2", "postgres and redis services answer through drivers") do
    app = DepotApplication.boot(ROOT, ENV)
    AddNamedStatusToOrders.up(app.store)
    counts = app.sync_database
    app.warm_cache
    counts["depot_parts"] >= 5 &&
      app.postgres.part_on_hand("PUMP-40") == 14 &&
      app.cache.health["cache"] == "ok" &&
      app.cache.stock_position("PUMP-40")["on_hand"] == 14
  end
  check("AC2", "api service answers health over http") do
    require "net/http"
    base = ENV.fetch("API_BASE_URL", "http://api:8080")
    response = Net::HTTP.get_response(URI("#{base}/health"))
    body = JSON.parse(response.body)
    response.code == "200" && body["status"] == "ok" &&
      body["database"]["database"] == "ok" &&
      body["cache"]["cache"] == "ok"
  end
end

check("AC5", "license and provenance grant present") do
  license = File.read(File.join(ROOT, "LICENSE"))
  licensing = File.read(File.join(ROOT, "LICENSING.md"))
  license.include?("MIT License") &&
    license.include?("Permission is hereby granted") &&
    licensing.include?("AI model training") &&
    licensing.include?("SPDX")
end
check("AC5", "spdx inventory has no copyleft dependency") do
  inventory = JSON.parse(File.read(File.join(ROOT, "spdx_inventory.json")))
  inventory["copyleft_hits"] == [] && inventory["unknown_licences"] == [] &&
    inventory["spdx_table"].size >= 8
end

puts "verify: #{$checks - $failures.size}/#{$checks} checks passed"
if $failures.empty?
  puts "verify: PASS"
  exit 0
else
  puts "verify: FAIL (#{$failures.size} failing)"
  exit 1
end

# frozen_string_literal: true

require_relative "test_helper"

test "catalog search zones and listing pagination" do
  catalog = PartCatalog.new(fresh_store)
  assert_equal 5, catalog.all.size
  assert catalog.search("pump").any? { |part| part[:sku] == "PUMP-40" }
  assert_equal %w[A1 B2 C3], catalog.zones
  assert_equal %w[FILTER-7 SEAL-KIT], catalog.low_stock.map { |part| part[:sku] }.sort
  page = catalog.listing(page: 2, per_page: 2)
  assert_equal 2, page.rows.size
  assert_equal 3, page.total_pages
  assert_equal 88, catalog.total_units
end

test "lot inventory buckets preview and reconciliation" do
  lots = LotInventory.new(fresh_store)
  assert_equal "2026-03-01", lots.earliest_expiry("PUMP-40")
  preview = lots.allocation_preview("PUMP-40", 9)
  assert_equal [6, 3], preview[:allocations].map { |row| row[:quantity] }
  assert preview[:fulfilled]
  assert_equal 5, lots.allocation_preview("SEAL-KIT", 8)[:shortfall]
  assert lots.reconcile_all.all? { |row| row[:balanced] }
  buckets = lots.expiry_buckets("2026-01-01")
  assert_equal 9, buckets["watch"]
end

test "supplier directory lead times and incoming units" do
  suppliers = SupplierDirectory.new(fresh_store)
  assert_equal "SUP-DOCK", suppliers.fastest[:ref]
  assert_equal "SUP-DOCK", suppliers.most_reliable[:ref]
  assert_equal 12, suppliers.incoming_units("SEAL-KIT")
  assert_equal 10, suppliers.incoming_units("FILTER-7")
  assert suppliers.score("SUP-DOCK") > suppliers.score("SUP-VALVE")
end

test "receiving adds a lot and closes the shipment" do
  store = fresh_store
  receiving = ReceivingService.new(store)
  receipt = receiving.receive(
    shipment_id: "SHP-201", lot_id: "L-H", quantity: 12,
    expires_on: "2026-08-01"
  )
  assert_equal "SEAL-KIT", receipt[:sku]
  assert_equal 15, store.stock_on_hand("SEAL-KIT")
  assert_equal 12, store.lot_quantity("SEAL-KIT", "L-H")
  assert_equal "received", store.shipments["SHP-201"][:status]
  assert_raises(ArgumentError) do
    receiving.receive(shipment_id: "SHP-201", lot_id: "L-I",
                      quantity: 1, expires_on: "2026-09-01")
  end
end

test "cycle count variance grading and application" do
  store = fresh_store
  counts = CycleCountService.new(store)
  entry = counts.record_count(sku: "VALVE-9", counted: 19)
  assert_equal(-1, entry[:variance])
  assert_equal "small", entry[:grade]
  counts.apply_count(entry[:id])
  assert_equal 19, store.stock_on_hand("VALVE-9")
  assert_equal 19, store.lot_quantity("VALVE-9", "L-C")
  counts.apply_count(entry[:id])
  assert_equal 19, store.stock_on_hand("VALVE-9")
end

test "reorder planner suggests cover for low stock" do
  planner = ReorderPlanner.new(fresh_store)
  suggestion = planner.suggestion("SEAL-KIT", "2026-01-05", daily_demand: 2.0)
  assert suggestion[:needs_reorder]
  assert suggestion[:suggested_quantity].positive?
  assert_equal "2026-01-13", suggestion[:promised_on]
  plan = planner.plan("2026-01-05")
  assert plan.all? { |row| row[:suggested_quantity].positive? }
end

test "shipment planner waves and packing list" do
  planner = ShipmentPlanner.new(fresh_store)
  plan = planner.plan(101)
  assert plan[:ready]
  assert_equal 3, plan[:total_units]
  assert_equal ["A1"], plan[:waves].map { |wave| wave[:zone] }
  list = planner.packing_list(101)
  assert_includes list, "PUMP-40 x 2"
  assert_includes list, "EUR 444.96"
  assert planner.zone_workload["A1"].positive?
end

test "returns restock sellable and quarantine damaged" do
  store = fresh_store
  returns = ReturnsService.new(store)
  returns.inspect_return(301)
  assert_equal 21, store.stock_on_hand("VALVE-9")
  returns.inspect_return(302)
  assert_equal 3, store.stock_on_hand("SEAL-KIT")
  assert_equal 1, returns.quarantined_units
  row = returns.register(order_id: 101, sku: "PUMP-40", quantity: 1,
                         condition: "sellable")
  returns.inspect_return(row[:id])
  assert_equal 15, store.stock_on_hand("PUMP-40")
end

test "audit trail digest chain and outbox flow" do
  store = fresh_store
  audit = AuditTrail.new(store)
  audit.record("goods_received", actor: "receiving", subject: "SEAL-KIT")
  audit.record("cycle_count", actor: "counter", subject: "VALVE-9")
  assert audit.verify_chain
  assert_equal 1, audit.by_type("goods_received").size
  outbox = NotificationOutbox.new(store)
  message = outbox.low_stock_alert(store.part("SEAL-KIT"))
  assert_equal 1, outbox.pending_count
  outbox.mark_sent(message[:id])
  assert_equal 0, outbox.pending_count
end

test "import validator accepts fixture and rejects broken rows" do
  payload = JSON.parse(File.read(File.join(ROOT, "fixtures", "legacy_orders.json")))
  assert ImportValidator.new(payload).valid?
  broken = Marshal.load(Marshal.dump(payload))
  broken["parts"][0]["on_hand"] = 99
  broken["shipments"][0]["supplier_ref"] = "SUP-UNKNOWN"
  validator = ImportValidator.new(broken)
  refute validator.valid?
  assert validator.validate.messages.size >= 2
end

test "report builder daily board reconciles" do
  board = fresh_app.daily_board
  assert_equal 5, board["catalog"]["skus"]
  assert_equal 6, board["orders"]["orders"]
  assert_equal [], board["reconciliation"]["unbalanced_skus"]
  assert board["audit"]["chain_valid"]
  csv = ReportBuilder.new(fresh_store).csv_text
  assert_includes csv, "sku,on_hand,zone,supplier_ref,valuation_cents"
  assert_includes csv, "PUMP-40,14,A1,SUP-MARINE,168000"
end

test "order and inventory queries filter and project" do
  store = fresh_store
  orders = OrderQuery.new(store)
  assert_equal [102, 106], orders.by_customer("DEPOT-EAST-04").map { |row| row[:id] }
  assert_equal [101, 105], orders.containing_sku("PUMP-40").map { |row| row[:id] }
  inventory = InventoryQuery.new(store)
  position = inventory.position("SEAL-KIT", "2026-01-01")
  assert_equal 3, position[:on_hand]
  assert_equal 12, position[:incoming]
  assert_equal 15, inventory.projected_available("SEAL-KIT")
  assert_equal 0, inventory.shortfall_against("SEAL-KIT", 10)
end

test "date pagination validation and config helpers" do
  assert_equal "2026-01-12", DateRules.iso(DateRules.add_business_days("2026-01-09", 1))
  assert_equal "critical", DateRules.expiry_bucket("2026-01-20", "2026-01-01")
  page = Pagination.paginate((1..30).to_a, page: 9, per_page: 10)
  assert_equal 3, page.page
  assert_equal [21, 22, 23, 24, 25, 26, 27, 28, 29, 30], page.rows
  errors = Validation.errors
  Validation.require_sku(errors, "sku", "bad sku")
  assert errors.any?
  settings = ConfigLoader.load(
    { "DATABASE_URL" => "postgres://depot:secret@db:5432/depot",
      "REDIS_URL" => "redis://cache:6379/0", "REQUIRE_LIVE_INFRA" => "1" }
  )
  assert settings.live_infra_required?
  assert_equal "db", ConfigLoader.database_parts(settings.database_url)[:host]
  refute ConfigLoader.redacted(settings.database_url).include?("secret")
end

test "catalog helper and part serializer render stock" do
  store = fresh_store
  helper = CatalogHelper.new
  assert_equal "low stock", helper.stock_badge(store.part("SEAL-KIT"))
  assert_includes helper.catalog_table_html([store.part("PUMP-40")], "2026-01-01"), "PUMP-40"
  json = PartSerializer.new(store, "2026-01-01").as_json(store.part("PUMP-40"))
  assert_equal 14, json["on_hand"]
  assert_equal "L-A", json["lots"].first["lot_id"]
  assert_equal "watch", json["lots"].first["expiry_bucket"]
end

exit DepotTest.run if __FILE__ == $PROGRAM_NAME

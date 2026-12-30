# frozen_string_literal: true

require_relative "test_helper"
require "json"
require "stringio"

def http_call(app, method, path, body = nil, query = "")
  env = {
    "REQUEST_METHOD" => method, "PATH_INFO" => path,
    "QUERY_STRING" => query,
    "rack.input" => StringIO.new(body ? JSON.generate(body) : "")
  }
  status, headers, chunks = app.call(env)
  payload = +""
  chunks.each { |chunk| payload << chunk }
  [status, headers, payload]
end

test "json keeps frozen fields and gains named status" do
  store = fresh_store
  AddNamedStatusToOrders.up(store)
  json = OrdersController.new(store).show_json(101)
  assert_equal %w[currency id lines status status_code total_cents], json.keys.sort
  assert_equal "pending", json["status"]
  assert_equal 0, json["status_code"]
  assert_equal 44_496, json["total_cents"]
  assert_equal "EUR", json["currency"]
  assert_equal({ "sku" => "PUMP-40", "quantity" => 2, "unit_price_cents" => 18_500 },
               json["lines"].first)
end

test "html shows named status and same total as json" do
  store = fresh_store
  AddNamedStatusToOrders.up(store)
  html = OrdersController.new(store).show_html(102)
  assert_includes html, "reserved"
  assert_includes html, "EUR 636.12"
end

test "order routes keep the four public endpoints" do
  assert_equal ["GET /orders/:id", "GET /api/orders/:id",
                "POST /orders/:id/reservations",
                "DELETE /reservations/:id"],
               DepotRoutes.order_paths
end

test "http health and catalog endpoints respond" do
  app = DepotHttpApp.new(fresh_app)
  status, _headers, payload = http_call(app, "GET", "/health")
  assert_equal 200, status
  health = JSON.parse(payload)
  assert_equal "ok", health["status"]
  assert_equal 5, health["parts"]
  status, _headers, payload = http_call(app, "GET", "/parts", nil, "q=pump")
  assert_equal 200, status
  parts = JSON.parse(payload)["parts"]
  assert parts.any? { |row| row["sku"] == "PUMP-40" }
end

test "http order json and html endpoints respond" do
  application = fresh_app
  AddNamedStatusToOrders.up(application.store)
  app = DepotHttpApp.new(application)
  status, _headers, payload = http_call(app, "GET", "/api/orders/101")
  assert_equal 200, status
  assert_equal "pending", JSON.parse(payload)["status"]
  status, _headers, payload = http_call(app, "GET", "/orders/102")
  assert_equal 200, status
  assert_includes payload, "reserved"
  assert_includes payload, "EUR 636.12"
end

test "http reservation create and cancel flow" do
  application = fresh_app
  AddNamedStatusToOrders.up(application.store)
  app = DepotHttpApp.new(application)
  status, _headers, payload = http_call(
    app, "POST", "/orders/101/reservations", { "idempotency_key" => "http-1" }
  )
  assert_equal 201, status
  created = JSON.parse(payload)
  assert_equal "reserved", created["status"]
  status, _headers, payload = http_call(
    app, "POST", "/orders/101/reservations", { "idempotency_key" => "http-1" }
  )
  assert_equal created["reservation_id"], JSON.parse(payload)["reservation_id"]
  assert_equal 12, application.store.stock_on_hand("PUMP-40")
  status, _headers, payload = http_call(
    app, "DELETE", "/reservations/#{created['reservation_id']}"
  )
  assert_equal 200, status
  assert_equal "cancelled", JSON.parse(payload)["status"]
  assert_equal 14, application.store.stock_on_hand("PUMP-40")
end

test "http unknown path returns json 404" do
  app = DepotHttpApp.new(fresh_app)
  status, _headers, payload = http_call(app, "GET", "/nope")
  assert_equal 404, status
  assert_equal "not found", JSON.parse(payload)["error"]
end

test "seed loads identical stock and totals twice" do
  first = fresh_store
  second = fresh_store
  assert_equal 14, first.stock_on_hand("PUMP-40")
  assert_equal first.order(101)[:total_cents], second.order(101)[:total_cents]
  assert_equal first.table_counts, second.table_counts
end

exit DepotTest.run if __FILE__ == $PROGRAM_NAME

# frozen_string_literal: true

require_relative "test_helper"
require "json"
require "net/http"
require "securerandom"

LIVE = ENV["REQUIRE_LIVE_INFRA"] == "1"

test "live configuration parsing for db and cache services" do
  settings = ConfigLoader.load(ENV, ROOT)
  if LIVE
    assert settings.database_configured?, "DATABASE_URL missing in live mode"
    assert settings.cache_configured?, "REDIS_URL missing in live mode"
    assert_includes %w[db 127.0.0.1 localhost], ConfigLoader.database_parts(settings.database_url)[:host]
    assert_includes %w[cache 127.0.0.1 localhost], ConfigLoader.redis_parts(settings.redis_url)[:host]
  else
    gateway = PostgresGateway.new(settings, ROOT)
    cache = RedisCache.new(settings)
    assert_equal "memory", cache.health["cache"] unless settings.cache_configured?
    assert gateway.is_a?(PostgresGateway)
  end
end

test "postgres driver syncs store and reads rows back" do
  next true unless LIVE

  require "pg"
  app = fresh_app(ENV)
  AddNamedStatusToOrders.up(app.store)
  counts = app.sync_database
  assert counts["depot_parts"] >= 5
  assert counts["depot_orders"] >= 6
  assert_equal 14, app.postgres.part_on_hand("PUMP-40")
  row = app.postgres.order_row(101)
  assert_equal "pending", row["status"]
  assert_equal 0, row["status_code"].to_i
end

test "redis driver caches stock position with ttl" do
  next true unless LIVE

  require "redis"
  app = fresh_app(ENV)
  assert_equal "ok", app.cache.health["cache"]
  key = "probe:#{SecureRandom.hex(6)}"
  app.cache.write(key, { "value" => 42 }, ttl: 30)
  assert_equal 42, app.cache.read(key)["value"]
  app.cache.delete(key)
  assert_equal nil, app.cache.read(key)
  app.warm_cache
  assert_equal 14, app.cache.stock_position("PUMP-40")["on_hand"]
end

test "api service answers health and order over http" do
  next true unless LIVE

  base = ENV.fetch("API_BASE_URL", "http://api:8080")
  health = Net::HTTP.get_response(URI("#{base}/health"))
  assert_equal "200", health.code
  body = JSON.parse(health.body)
  assert_equal "ok", body["status"]
  assert_equal "ok", body["database"]["database"]
  assert_equal "ok", body["cache"]["cache"]
  order = Net::HTTP.get_response(URI("#{base}/api/orders/101"))
  assert_equal "200", order.code
  parsed = JSON.parse(order.body)
  assert_equal 101, parsed["id"]
  assert parsed.key?("status_code")
  assert parsed.key?("total_cents")
end

test "reservation flow persists to postgres and redis" do
  next true unless LIVE

  app = fresh_app(ENV)
  AddNamedStatusToOrders.up(app.store)
  result = app.create_reservation(
    order_id: 106, idempotency_key: "live-#{SecureRandom.hex(6)}"
  )
  assert_equal "reserved", result[:status]
  counts = app.sync_database
  assert counts["depot_reservations"] >= 1
  assert_equal 38, app.postgres.part_on_hand("HOSE-25")
  assert_equal 38, app.cache.stock_position("HOSE-25")["on_hand"]
end

test "puma and rack drivers load in the live image" do
  next true unless LIVE

  require "puma"
  require "rack"
  assert defined?(Puma::Server)
  assert defined?(Rack::Request)
end

exit DepotTest.run if __FILE__ == $PROGRAM_NAME

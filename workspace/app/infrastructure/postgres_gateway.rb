# frozen_string_literal: true

require "json"

# Postgres persistence through the pg driver. The gateway mirrors
# the working set into depot tables, records reservation audit rows,
# and answers health and count queries for the live stack. Schema
# text lives in db/init/001_schema.sql at the package root and is
# applied here as well so a fresh database volume converges.
class PostgresGateway
  TABLES = %w[depot_parts depot_orders depot_reservations depot_audit].freeze

  attr_reader :settings

  def initialize(settings, root)
    @settings = settings
    @root = root
    @connection = nil
  end

  def configured?
    @settings.database_configured?
  end

  def connect
    return @connection if @connection
    raise "DATABASE_URL is not configured" unless configured?

    require "pg"
    parts = ConfigLoader.database_parts(@settings.database_url)
    @connection = PG.connect(
      host: parts[:host], port: parts[:port], dbname: parts[:dbname],
      user: parts[:user], password: parts[:password],
      connect_timeout: 5
    )
    @connection.exec("SET client_min_messages TO WARNING")
    @connection.type_map_for_results = PG::BasicTypeMapForResults.new(@connection)
    @connection
  end

  def close
    @connection&.close
    @connection = nil
  end

  def schema_sql
    path = File.join(@root, "db", "init", "001_schema.sql")
    File.read(path)
  end

  def ensure_schema
    connect.exec(schema_sql)
    true
  end

  def health
    return { "database" => "not configured" } unless configured?

    row = connect.exec_params("SELECT 1 AS ok").first
    { "database" => "ok", "probe" => row["ok"].to_i }
  rescue StandardError => e
    { "database" => "error", "detail" => e.class.name }
  end

  def sync_store(store)
    ensure_schema
    connection = connect
    connection.transaction do
      store.parts.each_value { |part| upsert_part(connection, part) }
      store.orders.each_value { |order| upsert_order(connection, order) }
      store.reservations.each_value { |row| upsert_reservation(connection, row) }
    end
    counts
  end

  def upsert_part(connection, part)
    connection.exec_params(
      "INSERT INTO depot_parts (sku, name, zone, on_hand, supplier_ref, lots) " \
      "VALUES ($1, $2, $3, $4, $5, $6::jsonb) " \
      "ON CONFLICT (sku) DO UPDATE SET name = EXCLUDED.name, " \
      "zone = EXCLUDED.zone, on_hand = EXCLUDED.on_hand, " \
      "supplier_ref = EXCLUDED.supplier_ref, lots = EXCLUDED.lots",
      [part[:sku], part[:name], part[:zone], part[:on_hand],
       part[:supplier_ref], JSON.generate(part[:lots])]
    )
  end

  def upsert_order(connection, order)
    connection.exec_params(
      "INSERT INTO depot_orders " \
      "(id, customer_ref, status_code, status, total_cents, currency, lines) " \
      "VALUES ($1, $2, $3, $4, $5, $6, $7::jsonb) " \
      "ON CONFLICT (id) DO UPDATE SET status_code = EXCLUDED.status_code, " \
      "status = EXCLUDED.status, total_cents = EXCLUDED.total_cents, " \
      "lines = EXCLUDED.lines",
      [order[:id], order[:customer_ref], order[:status_code], order[:status],
       order[:total_cents], order[:currency], JSON.generate(order[:lines])]
    )
  end

  def upsert_reservation(connection, row)
    connection.exec_params(
      "INSERT INTO depot_reservations (id, order_id, status, allocations, idempotency_key) " \
      "VALUES ($1, $2, $3, $4::jsonb, $5) " \
      "ON CONFLICT (id) DO UPDATE SET status = EXCLUDED.status, " \
      "allocations = EXCLUDED.allocations",
      [row[:id], row[:order_id], row[:status],
       JSON.generate(row[:allocations]), row[:idempotency_key]]
    )
  end

  def record_audit(event_type, subject, details)
    ensure_schema
    connect.exec_params(
      "INSERT INTO depot_audit (event_type, subject, details) VALUES ($1, $2, $3::jsonb)",
      [event_type.to_s, subject.to_s, JSON.generate(details)]
    )
    true
  end

  def counts
    ensure_schema
    result = {}
    TABLES.each do |table|
      row = connect.exec_params("SELECT COUNT(*) AS n FROM #{table}").first
      result[table] = row["n"].to_i
    end
    result
  end

  def part_on_hand(sku)
    ensure_schema
    row = connect.exec_params(
      "SELECT on_hand FROM depot_parts WHERE sku = $1", [sku]
    ).first
    row ? row["on_hand"].to_i : nil
  end

  def order_row(order_id)
    ensure_schema
    connect.exec_params(
      "SELECT id, status_code, status, total_cents FROM depot_orders WHERE id = $1",
      [order_id]
    ).first
  end
end

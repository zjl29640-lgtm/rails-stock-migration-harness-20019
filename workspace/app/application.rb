# frozen_string_literal: true

require "date"
require "json"

# Application facade joining every depot flow behind one object.
# The HTTP layer, the seed entrypoint, and the operations board all
# call through here so module wiring stays in a single place.
class DepotApplication
  attr_reader :store, :settings, :root, :catalog, :lots, :suppliers,
              :orders_query, :inventory, :audit, :outbox, :receiving,
              :cycle_counts, :reorder, :shipments, :returns, :reports,
              :postgres, :cache, :controller

  def initialize(store, settings:, root:)
    @store = store
    @settings = settings
    @root = root
    @catalog = PartCatalog.new(store)
    @lots = LotInventory.new(store)
    @suppliers = SupplierDirectory.new(store)
    @orders_query = OrderQuery.new(store)
    @inventory = InventoryQuery.new(store)
    @audit = AuditTrail.new(store)
    @outbox = NotificationOutbox.new(store)
    @receiving = ReceivingService.new(store)
    @cycle_counts = CycleCountService.new(store)
    @reorder = ReorderPlanner.new(store)
    @shipments = ShipmentPlanner.new(store)
    @returns = ReturnsService.new(store)
    @reports = ReportBuilder.new(store)
    @postgres = PostgresGateway.new(settings, root)
    @cache = RedisCache.new(settings)
    @controller = OrdersController.new(store)
    @catalog_helper = CatalogHelper.new
    @part_serializer = PartSerializer.new(store)
  end

  def self.boot(root, env = ENV)
    settings = ConfigLoader.load(env, root)
    fixture = settings.fixture_path
    payload = JSON.parse(File.read(fixture))
    ImportValidator.new(payload).validate.raise_if_any!
    store = DepotStore.new(payload)
    new(store, settings: settings, root: root)
  end

  def today
    Date.today.iso8601
  end

  def health
    {
      "status" => "ok",
      "parts" => @catalog.all.size,
      "orders" => @orders_query.all.size,
      "config" => ConfigLoader.summary(@settings),
      "database" => @postgres.health,
      "cache" => @cache.health,
      "audit_chain_valid" => @audit.verify_chain
    }
  end

  def warm_cache
    @inventory.board(today).each do |row|
      @cache.cache_stock_position(row[:sku], row)
    end
    @cache.publish_outbox_count(@outbox.pending_count)
    @catalog.all.map { |part| part[:sku] }
  end

  def sync_database
    return { "database" => "not configured" } unless @postgres.configured?

    counts = @postgres.sync_store(@store)
    @postgres.record_audit("store_synced", "depot", counts)
    counts
  end

  def stock_board
    @inventory.board(today).map do |row|
      cached = @cache.stock_position(row[:sku])
      row.merge(cached: !cached.nil?)
    end
  end

  def catalog_listing(term: nil, zone: nil, page: 1, per_page: 25)
    page_rows = @catalog.listing(term: term, zone: zone, page: page, per_page: per_page)
    {
      "parts" => @part_serializer.collection_json(page_rows.rows),
      "pagination" => page_rows.metadata
    }
  end

  def catalog_html
    @catalog_helper.catalog_table_html(@catalog.all, today)
  end

  def order_json(order_id)
    @controller.show_json(order_id)
  end

  def order_html(order_id)
    @controller.show_html(order_id)
  end

  def create_reservation(order_id:, idempotency_key: nil, actor: "desk")
    result = @controller.create_reservation(
      order_id: order_id, idempotency_key: idempotency_key
    )
    @audit.record("reservation_created", actor: actor,
                  subject: "order:#{order_id}",
                  details: { reservation_id: result[:reservation_id] })
    @store.order(order_id)[:lines].each do |line|
      @cache.invalidate_stock(line[:sku])
    end
    warm_cache
    result
  end

  def cancel_reservation(reservation_id:, actor: "desk")
    result = @controller.cancel_reservation(reservation_id: reservation_id)
    @audit.record("reservation_cancelled", actor: actor,
                  subject: "reservation:#{reservation_id}", details: {})
    warm_cache
    result
  end

  def receive_goods(shipment_id:, lot_id:, quantity:, expires_on:)
    receipt = @receiving.receive(
      shipment_id: shipment_id, lot_id: lot_id,
      quantity: quantity, expires_on: expires_on
    )
    @cache.invalidate_stock(receipt[:sku])
    warm_cache
    receipt
  end

  def daily_board
    board = @reports.daily_board(today)
    board["reorder_plan"] = @reorder.plan(today).map { |row| row.transform_keys(&:to_s) }
    board["shipment_ready"] = @shipments.ready_order_ids
    board["shipment_blocked"] = @shipments.blocked_order_ids
    board["returns"] = @returns.summary
    board["cycle_counts"] = @cycle_counts.summary
    board["attention"] = @inventory.attention(today).map { |row| row.transform_keys(&:to_s) }
    board
  end

  def queue_alerts
    messages = []
    @catalog.low_stock.each { |part| messages << @outbox.low_stock_alert(part) }
    @lots.expiring_within(today, 90).each do |row|
      messages << @outbox.expiry_alert(row)
    end
    @cache.publish_outbox_count(@outbox.pending_count)
    messages
  end

  def migrate_status!
    report = AddNamedStatusToOrders.up(@store)
    @audit.record("status_migration_up", actor: "system",
                  subject: "orders", details: report.transform_keys(&:to_s))
    report
  end

  def rollback_status!
    report = AddNamedStatusToOrders.down(@store)
    @audit.record("status_migration_down", actor: "system",
                  subject: "orders", details: report.transform_keys(&:to_s))
    report
  end

  def routes
    DepotRoutes.paths
  end
end

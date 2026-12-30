# frozen_string_literal: true

# Load order for the monolith. Library helpers first, then models,
# queries, services, presentation adapters, infrastructure, and the
# application facade. Extracted classes under app/services and
# app/models are picked up when present so the same boot path serves
# every stage of the codebase.
module DepotBoot
  WORKSPACE = File.expand_path("..", __dir__)
  ROOT = File.expand_path("..", WORKSPACE)

  ORDERED = %w[
    app/lib/money_formatter.rb
    app/lib/date_rules.rb
    app/lib/pagination.rb
    app/lib/validation.rb
    app/lib/config_loader.rb
    app/models/depot_store.rb
    app/models/catalog.rb
    app/models/lot_inventory.rb
    app/models/supplier_directory.rb
    app/helpers/orders_helper.rb
    app/helpers/catalog_helper.rb
    app/serializers/order_serializer.rb
    app/serializers/part_serializer.rb
    app/queries/order_query.rb
    app/queries/inventory_query.rb
    app/services/audit_trail.rb
    app/services/notification_outbox.rb
    app/services/receiving_service.rb
    app/services/cycle_count_service.rb
    app/services/reorder_planner.rb
    app/services/shipment_planner.rb
    app/services/returns_service.rb
    app/services/report_builder.rb
    app/services/import_validator.rb
    app/controllers/orders_controller.rb
    config/routes.rb
    db/migrate/20260101000001_add_named_status_to_orders.rb
    app/infrastructure/postgres_gateway.rb
    app/infrastructure/redis_cache.rb
    app/application.rb
    app/infrastructure/http_app.rb
  ].freeze

  OPTIONAL = %w[
    app/models/order_status.rb
    app/services/pricing_policy.rb
    app/queries/stock_position_query.rb
    app/services/reservation_service.rb
  ].freeze

  def self.load_all
    OPTIONAL.each do |rel|
      path = File.join(WORKSPACE, rel)
      require path if File.file?(path) && rel.include?("order_status")
    end
    ORDERED.each do |rel|
      require File.join(WORKSPACE, rel)
    end
    OPTIONAL.each do |rel|
      path = File.join(WORKSPACE, rel)
      require path if File.file?(path)
    end
    true
  end

  def self.application(env = ENV)
    load_all
    DepotApplication.boot(ROOT, env)
  end

  def self.store_from_fixture
    load_all
    DepotStore.from_fixture(File.join(ROOT, "fixtures", "legacy_orders.json"))
  end
end

DepotBoot.load_all

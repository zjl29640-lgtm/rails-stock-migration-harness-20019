# frozen_string_literal: true

require_relative "../app/boot"
require "json"

# Deterministic seed entrypoint. Synthetic depot rows load from the
# shared fixture so every run starts from identical figures, then
# the working set is mirrored to Postgres and the cache when the
# compose environment supplies those services.
module DepotSeeds
  def self.load_store(root)
    payload = JSON.parse(
      File.read(File.join(root, "fixtures", "legacy_orders.json"))
    )
    ImportValidator.new(payload).validate.raise_if_any!
    DepotStore.new(payload)
  end

  def self.seed!(root, env = ENV)
    application = DepotApplication.boot(root, env)
    application.warm_cache
    application.sync_database if application.settings.database_configured?
    application
  end
end

if __FILE__ == $PROGRAM_NAME
  root = DepotBoot::ROOT
  application = DepotSeeds.seed!(root)
  store = application.store
  puts "seeded parts=#{store.parts.size} orders=#{store.orders.size} " \
       "suppliers=#{store.suppliers.size} shipments=#{store.shipments.size}"
  puts "health database=#{application.health['database']['database']} " \
       "cache=#{application.health['cache']['cache']}"
end

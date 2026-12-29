# frozen_string_literal: true

require_relative "../app/models/depot_store"

# Deterministic seed entrypoint. All depot rows are synthetic and
# loaded from the shared fixture so every run starts identical.
module DepotSeeds
  def self.load_store(root)
    DepotStore.from_fixture(File.join(root, "fixtures", "legacy_orders.json"))
  end
end

if __FILE__ == $PROGRAM_NAME
  root = File.expand_path("../..", __dir__)
  store = DepotSeeds.load_store(root)
  puts "seeded parts=#{store.parts.size} orders=#{store.orders.size}"
end

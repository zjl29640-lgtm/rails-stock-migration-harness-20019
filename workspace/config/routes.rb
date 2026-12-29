# frozen_string_literal: true

# Route table for the depot monolith. Paths and verbs are part of the
# public contract and stay unchanged through the refactor.
module DepotRoutes
  TABLE = [
    ["GET", "/orders/:id", "orders#show"],
    ["GET", "/api/orders/:id", "orders#show_json"],
    ["POST", "/orders/:id/reservations", "orders#create_reservation"],
    ["DELETE", "/reservations/:id", "orders#cancel_reservation"]
  ].freeze

  def self.paths
    TABLE.map { |verb, path, _action| "#{verb} #{path}" }
  end
end

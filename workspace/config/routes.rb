# frozen_string_literal: true

# Route table for the depot monolith. Order paths and verbs are
# part of the partner contract; catalog and report reads sit beside
# them for the operations desk.
module DepotRoutes
  TABLE = [
    ["GET", "/orders/:id", "orders#show"],
    ["GET", "/api/orders/:id", "orders#show_json"],
    ["POST", "/orders/:id/reservations", "orders#create_reservation"],
    ["DELETE", "/reservations/:id", "orders#cancel_reservation"],
    ["GET", "/health", "health#show"],
    ["GET", "/parts", "parts#index"],
    ["GET", "/stock-board", "stock_board#show"],
    ["GET", "/reports/daily", "reports#daily"],
    ["GET", "/catalog.html", "parts#catalog"]
  ].freeze

  def self.paths
    TABLE.map { |verb, path, _action| "#{verb} #{path}" }
  end

  def self.order_paths
    paths.first(4)
  end

  def self.action_for(verb, path)
    row = TABLE.find { |entry| entry[0] == verb && entry[1] == path }
    row ? row[2] : nil
  end
end

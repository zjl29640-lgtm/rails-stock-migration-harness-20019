# frozen_string_literal: true

require "json"
require "uri"

# Rack interface for the depot monolith. Routing mirrors
# config/routes.rb; JSON and HTML adapters share the application
# facade so both surfaces report the same figures.
class DepotHttpApp
  def initialize(application)
    @app = application
  end

  def call(env)
    method = env["REQUEST_METHOD"]
    path = env["PATH_INFO"]
    params = parse_params(env)
    route(method, path, params, env)
  rescue KeyError => e
    json_response(404, { "error" => "not found", "detail" => e.message })
  rescue ArgumentError => e
    json_response(422, { "error" => "invalid", "detail" => e.message })
  rescue StandardError => e
    json_response(500, { "error" => "internal", "detail" => e.class.name })
  end

  def route(method, path, params, env)
    case [method, path]
    when ["GET", "/health"]
      json_response(200, @app.health)
    when ["GET", "/parts"]
      json_response(200, @app.catalog_listing(
                           term: params["q"], zone: params["zone"],
                           page: params.fetch("page", "1").to_i,
                           per_page: params.fetch("per_page", "25").to_i
                         ))
    when ["GET", "/stock-board"]
      json_response(200, { "rows" => @app.stock_board.map { |row| stringify(row) } })
    when ["GET", "/reports/daily"]
      json_response(200, @app.daily_board)
    when ["GET", "/catalog.html"]
      html_response(200, @app.catalog_html)
    else
      route_order(method, path, params, env)
    end
  end

  def route_order(method, path, params, env)
    if method == "GET" && (match = %r{\A/api/orders/(\d+)\z}.match(path))
      json_response(200, @app.order_json(match[1].to_i))
    elsif method == "GET" && (match = %r{\A/orders/(\d+)\z}.match(path))
      html_response(200, @app.order_html(match[1].to_i))
    elsif method == "POST" && (match = %r{\A/orders/(\d+)/reservations\z}.match(path))
      body = read_json_body(env)
      key = body["idempotency_key"] || params["idempotency_key"] ||
            env["HTTP_IDEMPOTENCY_KEY"]
      result = @app.create_reservation(
        order_id: match[1].to_i, idempotency_key: key
      )
      json_response(201, stringify(result))
    elsif method == "DELETE" && (match = %r{\A/reservations/(\d+)\z}.match(path))
      result = @app.cancel_reservation(reservation_id: match[1].to_i)
      json_response(200, stringify(result))
    else
      json_response(404, { "error" => "not found", "path" => path })
    end
  end

  def parse_params(env)
    query = env["QUERY_STRING"].to_s
    return {} if query.empty?

    URI.decode_www_form(query).to_h
  rescue ArgumentError
    {}
  end

  def read_json_body(env)
    input = env["rack.input"]
    return {} if input.nil?

    text = input.read
    input.rewind if input.respond_to?(:rewind)
    return {} if text.nil? || text.strip.empty?

    parsed = JSON.parse(text)
    parsed.is_a?(Hash) ? parsed : {}
  rescue JSON::ParserError
    {}
  end

  def stringify(row)
    row.transform_keys(&:to_s)
  end

  def json_response(status, payload)
    body = JSON.generate(payload)
    [status,
     { "content-type" => "application/json", "content-length" => body.bytesize.to_s },
     [body]]
  end

  def html_response(status, body)
    [status,
     { "content-type" => "text/html", "content-length" => body.bytesize.to_s },
     [body]]
  end
end

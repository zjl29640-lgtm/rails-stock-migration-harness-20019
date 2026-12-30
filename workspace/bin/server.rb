# frozen_string_literal: true

# HTTP entrypoint for the api service. Boots the application, warms
# the cache, mirrors the working set into Postgres when configured,
# and serves the Rack app through Puma.
require_relative "../app/boot"

root = DepotBoot::ROOT
application = DepotApplication.boot(root)
application.migrate_status!
application.warm_cache
if application.settings.database_configured?
  application.sync_database
end
if application.settings.require_live_infra
  health = application.health
  unless health["database"]["database"] == "ok" &&
         health["cache"]["cache"] == "ok"
    warn "live infrastructure check failed: #{health.inspect}"
    exit 1
  end
end

app = DepotHttpApp.new(application)
host = application.settings.api_host
port = application.settings.api_port

begin
  require "puma"
  server = Puma::Server.new(app)
  server.add_tcp_listener(host, port)
  puts "depot api listening on #{host}:#{port}"
  server.run.join
rescue LoadError
  require "socket"
  require "stringio"
  tcp = TCPServer.new(host, port)
  puts "depot api listening on #{host}:#{port} (socket fallback)"
  loop do
    client = tcp.accept
    request_line = client.gets
    if request_line.nil?
      client.close
      next
    end
    headers = {}
    while (line = client.gets) && line != "\r\n"
      name, _colon, value = line.partition(":")
      headers[name.strip.downcase] = value.strip
    end
    length = headers.fetch("content-length", "0").to_i
    body = length.positive? ? client.read(length) : ""
    method, target, _version = request_line.split(" ")
    path, _mark, query = target.partition("?")
    env = {
      "REQUEST_METHOD" => method, "PATH_INFO" => path,
      "QUERY_STRING" => query, "rack.input" => StringIO.new(body.to_s),
      "HTTP_IDEMPOTENCY_KEY" => headers["idempotency-key"]
    }
    status, response_headers, response_body = app.call(env)
    payload = +""
    response_body.each { |chunk| payload << chunk }
    client.write "HTTP/1.1 #{status} OK\r\n"
    response_headers.each { |name, value| client.write "#{name}: #{value}\r\n" }
    client.write "connection: close\r\n\r\n#{payload}"
    client.close
  end
end

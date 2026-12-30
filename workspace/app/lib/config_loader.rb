# frozen_string_literal: true

require "uri"

# Runtime configuration read from the environment. Compose supplies
# DATABASE_URL and REDIS_URL pointing at the db and cache services;
# a plain checkout runs the domain core with local defaults.
module ConfigLoader
  Settings = Struct.new(
    :database_url, :redis_url, :api_host, :api_port,
    :require_live_infra, :cache_ttl_seconds, :fixture_path,
    keyword_init: true
  ) do
    def live_infra_required?
      require_live_infra
    end

    def database_configured?
      !database_url.nil? && !database_url.empty?
    end

    def cache_configured?
      !redis_url.nil? && !redis_url.empty?
    end
  end

  def self.load(env = ENV, root = nil)
    Settings.new(
      database_url: env["DATABASE_URL"],
      redis_url: env["REDIS_URL"],
      api_host: env.fetch("API_HOST", "0.0.0.0"),
      api_port: env.fetch("API_PORT", "8080").to_i,
      require_live_infra: truthy?(env["REQUIRE_LIVE_INFRA"]),
      cache_ttl_seconds: env.fetch("CACHE_TTL_SECONDS", "60").to_i,
      fixture_path: env["FIXTURE_PATH"] || default_fixture(root)
    )
  end

  def self.truthy?(value)
    %w[1 true yes on].include?(value.to_s.strip.downcase)
  end

  def self.default_fixture(root)
    return nil if root.nil?

    File.join(root, "fixtures", "legacy_orders.json")
  end

  def self.database_parts(url)
    return {} if url.nil? || url.empty?

    uri = URI.parse(url)
    {
      host: uri.host, port: uri.port || 5432,
      dbname: uri.path.delete_prefix("/"),
      user: uri.user ? URI.decode_www_form_component(uri.user) : nil,
      password: uri.password ? URI.decode_www_form_component(uri.password) : nil
    }
  end

  def self.redis_parts(url)
    return {} if url.nil? || url.empty?

    uri = URI.parse(url)
    {
      host: uri.host, port: uri.port || 6379,
      db: uri.path.delete_prefix("/").to_i,
      password: uri.password ? URI.decode_www_form_component(uri.password) : nil
    }
  end

  def self.redacted(url)
    return nil if url.nil?

    uri = URI.parse(url)
    uri.password = "redacted" if uri.password
    uri.to_s
  rescue URI::InvalidURIError
    "invalid-url"
  end

  def self.summary(settings)
    {
      "database" => settings.database_configured? ? redacted(settings.database_url) : "not configured",
      "cache" => settings.cache_configured? ? redacted(settings.redis_url) : "not configured",
      "api" => "#{settings.api_host}:#{settings.api_port}",
      "require_live_infra" => settings.require_live_infra
    }
  end
end

# frozen_string_literal: true

require "json"

# Redis backed cache for stock positions and the pending outbox
# count, through the redis driver. When REDIS_URL is absent the
# same interface serves from process memory for a plain checkout;
# the compose stack always supplies the cache service.
class RedisCache
  PREFIX = "depot"

  attr_reader :settings

  def initialize(settings)
    @settings = settings
    @client = nil
    @memory = {}
    @memory_expiry = {}
  end

  def configured?
    @settings.cache_configured?
  end

  def client
    return @client if @client
    raise "REDIS_URL is not configured" unless configured?

    require "redis"
    @client = Redis.new(url: @settings.redis_url, timeout: 5)
  end

  def health
    return { "cache" => "memory" } unless configured?

    { "cache" => client.ping == "PONG" ? "ok" : "error" }
  rescue StandardError => e
    { "cache" => "error", "detail" => e.class.name }
  end

  def write(key, value, ttl: nil)
    ttl ||= @settings.cache_ttl_seconds
    payload = JSON.generate(value)
    if configured?
      client.set(namespaced(key), payload, ex: ttl)
    else
      @memory[key] = payload
      @memory_expiry[key] = Time.now.to_i + ttl
    end
    value
  end

  def read(key)
    payload = if configured?
                client.get(namespaced(key))
              elsif @memory_expiry[key] && @memory_expiry[key] < Time.now.to_i
                @memory.delete(key)
                nil
              else
                @memory[key]
              end
    payload ? JSON.parse(payload) : nil
  end

  def delete(key)
    if configured?
      client.del(namespaced(key))
    else
      @memory.delete(key)
      @memory_expiry.delete(key)
    end
    true
  end

  def fetch(key, ttl: nil)
    cached = read(key)
    return cached unless cached.nil?

    write(key, yield, ttl: ttl)
  end

  def cache_stock_position(sku, position)
    write("stock:#{sku}", position.transform_keys(&:to_s))
  end

  def stock_position(sku)
    read("stock:#{sku}")
  end

  def invalidate_stock(sku)
    delete("stock:#{sku}")
  end

  def publish_outbox_count(count)
    write("outbox:pending", { "pending" => count })
  end

  def outbox_count
    row = read("outbox:pending")
    row ? row["pending"].to_i : nil
  end

  def namespaced(key)
    "#{PREFIX}:#{key}"
  end
end

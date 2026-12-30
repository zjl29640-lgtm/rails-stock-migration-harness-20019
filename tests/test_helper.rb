# frozen_string_literal: true

# Small assertion harness shared by every behaviour test file.
# Each file registers named checks; run_all.rb executes the whole
# registry and a single file can also run on its own.

ROOT = File.expand_path("..", __dir__)
require File.join(ROOT, "workspace", "app", "boot")

module DepotTest
  @registry = []

  class << self
    attr_reader :registry

    def test(name, &block)
      @registry << [name, block]
    end

    def assert(condition, message = "assertion failed")
      raise message unless condition

      true
    end

    def assert_equal(expected, actual, message = nil)
      return true if expected == actual

      raise(message || "expected #{expected.inspect}, got #{actual.inspect}")
    end

    def assert_includes(collection, item, message = nil)
      return true if collection.include?(item)

      raise(message || "expected #{collection.inspect} to include #{item.inspect}")
    end

    def refute(condition, message = "expected a false value")
      raise message if condition

      true
    end

    def assert_raises(error_class)
      yield
      raise "expected #{error_class} to be raised"
    rescue error_class
      true
    end

    def fresh_store
      DepotStore.from_fixture(File.join(ROOT, "fixtures", "legacy_orders.json"))
    end

    def fresh_app(env = {})
      DepotApplication.boot(ROOT, env)
    end

    def lines(*rows)
      rows.map do |sku, quantity, price|
        { sku: sku, quantity: quantity, unit_price_cents: price }
      end
    end

    def run
      failures = []
      @registry.each do |name, block|
        block.call
        puts "PASS #{name}"
      rescue StandardError => e
        failures << name
        puts "FAIL #{name} (#{e.class}: #{e.message})"
      end
      puts "tests: #{@registry.size - failures.size}/#{@registry.size} passed"
      if failures.empty?
        puts "tests: PASS"
        0
      else
        puts "tests: FAIL (#{failures.size} failing)"
        1
      end
    end
  end
end

def test(name, &block)
  DepotTest.test(name, &block)
end

def assert(condition, message = "assertion failed")
  DepotTest.assert(condition, message)
end

def assert_equal(expected, actual, message = nil)
  DepotTest.assert_equal(expected, actual, message)
end

def assert_includes(collection, item, message = nil)
  DepotTest.assert_includes(collection, item, message)
end

def refute(condition, message = "expected a false value")
  DepotTest.refute(condition, message)
end

def assert_raises(error_class, &block)
  DepotTest.assert_raises(error_class, &block)
end

def fresh_store
  DepotTest.fresh_store
end

def fresh_app(env = {})
  DepotTest.fresh_app(env)
end

def order_lines(*rows)
  DepotTest.lines(*rows)
end

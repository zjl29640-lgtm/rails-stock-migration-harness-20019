# frozen_string_literal: true

require_relative "test_helper"
require "json"

def read_root(rel)
  File.read(File.join(ROOT, rel))
end

test "gemfile pins real database cache and server drivers" do
  gemfile = read_root("workspace/Gemfile")
  lock = read_root("workspace/Gemfile.lock")
  %w[pg redis puma rack rack-test].each do |name|
    assert_includes gemfile, %(gem "#{name}")
    assert_includes lock, "    #{name} ("
  end
  %w[redis-client connection_pool nio4r].each do |name|
    assert_includes lock, "    #{name} ("
  end
end

test "dockerfile installs drivers and excludes evaluation trees" do
  dockerfile = read_root("Dockerfile")
  assert_includes dockerfile, "ruby:3.3.6-slim-bookworm"
  assert_includes dockerfile, "libpq-dev"
  assert_includes dockerfile, "bundle install"
  assert_includes dockerfile, "COPY workspace ./workspace"
  %w[tests verifier solution checkpoints audit verification].each do |tree|
    refute dockerfile.include?("COPY #{tree}"),
           "Dockerfile copies #{tree}"
    refute dockerfile.include?("COPY . "),
           "Dockerfile copies the whole tree"
  end
end

test "compose wires db cache api solve and verify internally" do
  compose = read_root("docker-compose.yml")
  %w[db: cache: api: solve: verify:].each do |service|
    assert_includes compose, "  #{service}"
  end
  assert_includes compose, "postgres:16.4-alpine"
  assert_includes compose, "redis:7.2-alpine"
  assert_includes compose, "internal: true"
  assert_includes compose, "DATABASE_URL: postgres://depot:"
  assert_includes compose, "REDIS_URL: redis://cache:6379/0"
  assert_includes compose, "API_BASE_URL: http://api:8080"
  refute compose.include?("network_mode: none")
  refute compose.include?("network_mode: \"none\"")
end

test "spdx inventory covers direct and transitive gems" do
  inventory = JSON.parse(read_root("spdx_inventory.json"))
  names = inventory["spdx_table"].map { |row| row["component"] }
  %w[pg redis redis-client connection_pool puma nio4r rack rack-test].each do |name|
    assert_includes names, name
  end
  assert_equal [], inventory["copyleft_hits"]
  assert_equal [], inventory["unknown_licences"]
  inventory["spdx_table"].each do |row|
    refute row["spdx"].match?(/\b(A?GPL|LGPL)\b/), "copyleft licence #{row.inspect}"
  end
end

test "licence and provenance grant are present" do
  license = read_root("LICENSE")
  licensing = read_root("LICENSING.md")
  assert_includes license, "MIT License"
  assert_includes license, "Permission is hereby granted"
  assert_includes licensing, "AI model training"
  assert_includes licensing, "SPDX"
  assert_includes licensing, "pg"
  assert_includes licensing, "redis"
end

test "documentation describes drivers compose and contract" do
  instruction = read_root("instruction.md")
  assert_includes instruction, "PricingPolicy"
  assert_includes instruction, "ReservationService"
  assert_includes instruction, "pg"
  assert_includes instruction, "Redis"
  assert_includes instruction, "docker compose"
end

test "documentation has no banned punctuation forms" do
  banned = ["\u2014", "\u2013", "\u2022", "\u2192"]
  %w[instruction.md README.md LICENSING.md task.yaml].each do |rel|
    text = read_root(rel)
    banned.each do |mark|
      refute text.include?(mark), "#{rel} contains banned mark"
    end
    refute text.match?(/^- \*\*[^*]+\*\*:/), "#{rel} has bold label list"
  end
end

exit DepotTest.run if __FILE__ == $PROGRAM_NAME

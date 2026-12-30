# frozen_string_literal: true

require "date"

# Field level checks shared by receiving, returns, and import paths.
# Each check appends a readable message to an error list instead of
# raising, so operators see every problem in one pass.
module Validation
  SKU_PATTERN = /\A[A-Z0-9][A-Z0-9\-]{2,31}\z/
  REFERENCE_PATTERN = /\A[A-Z0-9][A-Z0-9\-]{2,63}\z/

  class Errors
    attr_reader :messages

    def initialize
      @messages = []
    end

    def add(field, message)
      @messages << "#{field} #{message}"
      self
    end

    def empty?
      @messages.empty?
    end

    def any?
      !empty?
    end

    def full_messages
      @messages.dup
    end

    def raise_if_any!
      raise ArgumentError, @messages.join("; ") if any?

      true
    end
  end

  def self.errors
    Errors.new
  end

  def self.require_present(errors, field, value)
    errors.add(field, "is required") if value.nil? || value.to_s.strip.empty?
    errors
  end

  def self.require_sku(errors, field, value)
    require_present(errors, field, value)
    if value && !SKU_PATTERN.match?(value.to_s)
      errors.add(field, "must be an upper case depot sku")
    end
    errors
  end

  def self.require_reference(errors, field, value)
    require_present(errors, field, value)
    if value && !REFERENCE_PATTERN.match?(value.to_s)
      errors.add(field, "must be an upper case reference")
    end
    errors
  end

  def self.require_positive_integer(errors, field, value)
    unless value.is_a?(Integer) && value.positive?
      errors.add(field, "must be a positive integer")
    end
    errors
  end

  def self.require_non_negative_integer(errors, field, value)
    unless value.is_a?(Integer) && !value.negative?
      errors.add(field, "must be a non negative integer")
    end
    errors
  end

  def self.require_iso_date(errors, field, value)
    Date.iso8601(value.to_s)
    errors
  rescue ArgumentError, TypeError
    errors.add(field, "must be an ISO date")
  end

  def self.require_inclusion(errors, field, value, allowed)
    errors.add(field, "must be one of #{allowed.join(', ')}") unless allowed.include?(value)
    errors
  end

  def self.require_currency(errors, field, value)
    require_inclusion(errors, field, value, %w[EUR USD GBP])
  end
end

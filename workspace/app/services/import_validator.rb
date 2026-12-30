# frozen_string_literal: true

require "json"

# Validation for seed and partner import payloads before rows reach
# the store. Checks shape, duplicate identifiers, lot arithmetic,
# and referential links between parts, orders, and suppliers.
class ImportValidator
  def initialize(payload)
    @payload = payload
  end

  def self.from_json(text)
    new(JSON.parse(text))
  end

  def validate
    errors = Validation.errors
    validate_parts(errors)
    validate_orders(errors)
    validate_suppliers(errors)
    validate_shipments(errors)
    errors
  end

  def valid?
    validate.empty?
  end

  def validate_parts(errors)
    skus = []
    Array(@payload["parts"]).each do |row|
      Validation.require_sku(errors, "parts.sku", row["sku"])
      Validation.require_present(errors, "parts.name", row["name"])
      Validation.require_non_negative_integer(errors, "parts.on_hand", row["on_hand"])
      errors.add("parts.sku", "is duplicated") if skus.include?(row["sku"])
      skus << row["sku"]
      lot_total = Array(row["lots"]).sum { |lot| lot["quantity"].to_i }
      if lot_total != row["on_hand"]
        errors.add("parts.lots", "total #{lot_total} differs from on_hand for #{row['sku']}")
      end
      Array(row["lots"]).each do |lot|
        Validation.require_iso_date(errors, "lots.expires_on", lot["expires_on"])
      end
    end
    errors.add("parts", "must not be empty") if skus.empty?
  end

  def validate_orders(errors)
    ids = []
    Array(@payload["orders"]).each do |row|
      errors.add("orders.id", "is duplicated") if ids.include?(row["id"])
      ids << row["id"]
      Validation.require_currency(errors, "orders.currency", row["currency"])
      Validation.require_non_negative_integer(errors, "orders.total_cents", row["total_cents"])
      Array(row["lines"]).each do |line|
        Validation.require_sku(errors, "lines.sku", line["sku"])
        Validation.require_positive_integer(errors, "lines.quantity", line["quantity"])
      end
    end
  end

  def validate_suppliers(errors)
    refs = []
    Array(@payload["suppliers"]).each do |row|
      Validation.require_reference(errors, "suppliers.ref", row["ref"])
      errors.add("suppliers.ref", "is duplicated") if refs.include?(row["ref"])
      refs << row["ref"]
      Validation.require_positive_integer(errors, "suppliers.lead_days", row["lead_days"])
    end
  end

  def validate_shipments(errors)
    supplier_refs = Array(@payload["suppliers"]).map { |row| row["ref"] }
    skus = Array(@payload["parts"]).map { |row| row["sku"] }
    Array(@payload["shipments"]).each do |row|
      unless supplier_refs.include?(row["supplier_ref"])
        errors.add("shipments.supplier_ref", "is unknown")
      end
      errors.add("shipments.sku", "is unknown") unless skus.include?(row["sku"])
      Validation.require_positive_integer(errors, "shipments.quantity", row["quantity"])
      Validation.require_iso_date(errors, "shipments.expected_on", row["expected_on"])
    end
  end

  def summary
    errors = validate
    {
      "valid" => errors.empty?, "messages" => errors.full_messages,
      "parts" => Array(@payload["parts"]).size,
      "orders" => Array(@payload["orders"]).size,
      "suppliers" => Array(@payload["suppliers"]).size,
      "shipments" => Array(@payload["shipments"]).size
    }
  end
end

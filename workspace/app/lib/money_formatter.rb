# frozen_string_literal: true

# Currency rendering and parsing for depot amounts. Amounts travel
# through the monolith as integer cents; this module owns the text
# form shown on pages, packing lists, and partner payloads.
module MoneyFormatter
  SYMBOLS = { "EUR" => "EUR", "USD" => "USD", "GBP" => "GBP" }.freeze
  SEPARATORS = { "EUR" => ".", "USD" => ".", "GBP" => "." }.freeze

  def self.format(cents, currency = "EUR")
    sign = cents.negative? ? "-" : ""
    magnitude = cents.abs
    whole = magnitude / 100
    fraction = magnitude % 100
    grouped = group_thousands(whole)
    "#{sign}#{label(currency)} #{grouped}#{SEPARATORS.fetch(currency, '.')}#{sprintf('%02d', fraction)}"
  end

  def self.label(currency)
    SYMBOLS.fetch(currency.to_s.upcase, currency.to_s.upcase)
  end

  def self.group_thousands(number)
    digits = number.to_s
    groups = []
    while digits.length > 3
      groups.unshift(digits[-3, 3])
      digits = digits[0...-3]
    end
    groups.unshift(digits)
    groups.join(",")
  end

  def self.parse(text)
    cleaned = text.to_s.strip.gsub(/[^0-9.\-]/, "")
    raise ArgumentError, "amount is blank" if cleaned.empty? || cleaned == "-"

    negative = cleaned.start_with?("-")
    cleaned = cleaned.delete_prefix("-").delete(",")
    whole, _dot, fraction = cleaned.partition(".")
    cents = (whole.empty? ? 0 : whole.to_i) * 100
    cents += fraction.ljust(2, "0")[0, 2].to_i unless fraction.empty?
    negative ? -cents : cents
  end

  def self.split_evenly(cents, shares)
    raise ArgumentError, "shares must be positive" unless shares.positive?

    base = cents / shares
    remainder = cents - (base * shares)
    Array.new(shares) { |index| base + (index < remainder.abs ? (remainder.negative? ? -1 : 1) : 0) }
  end

  def self.percentage_of(cents, percent)
    (cents * percent) / 100
  end

  def self.within_tolerance?(left, right, tolerance_cents)
    (left - right).abs <= tolerance_cents
  end

  def self.sum_amounts(rows, key = :total_cents)
    rows.sum { |row| row.fetch(key, 0) }
  end

  def self.average_cents(rows, key = :total_cents)
    return 0 if rows.empty?

    sum_amounts(rows, key) / rows.size
  end
end

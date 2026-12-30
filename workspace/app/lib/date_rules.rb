# frozen_string_literal: true

require "date"

# Calendar arithmetic for expiry windows, supplier lead times, and
# shipment promises. Dates are ISO strings at the edges and Date
# values inside the calculations.
module DateRules
  WEEKEND = [0, 6].freeze

  def self.parse(value)
    return value if value.is_a?(Date)
    return nil if value.nil? || value.to_s.empty?

    Date.iso8601(value.to_s)
  end

  def self.iso(date)
    parse(date)&.iso8601
  end

  def self.days_between(first, second)
    (parse(second) - parse(first)).to_i
  end

  def self.add_days(value, days)
    parse(value) + days
  end

  def self.business_day?(value)
    !WEEKEND.include?(parse(value).wday)
  end

  def self.add_business_days(value, count)
    date = parse(value)
    remaining = count.abs
    step = count.negative? ? -1 : 1
    while remaining.positive?
      date += step
      remaining -= 1 if business_day?(date)
    end
    date
  end

  def self.business_days_between(first, second)
    start = parse(first)
    finish = parse(second)
    return -business_days_between(finish, start) if finish < start

    (start...finish).count { |day| business_day?(day) }
  end

  def self.expiry_bucket(expires_on, today)
    remaining = days_between(today, expires_on)
    return "expired" if remaining.negative?
    return "critical" if remaining <= 30
    return "watch" if remaining <= 90
    return "steady" if remaining <= 180

    "long_dated"
  end

  def self.expires_within?(expires_on, today, window_days)
    remaining = days_between(today, expires_on)
    remaining >= 0 && remaining <= window_days
  end

  def self.promise_date(order_date, lead_days)
    add_business_days(order_date, lead_days)
  end

  def self.month_key(value)
    date = parse(value)
    sprintf("%04d-%02d", date.year, date.month)
  end

  def self.quarter_key(value)
    date = parse(value)
    "#{date.year}-Q#{((date.month - 1) / 3) + 1}"
  end

  def self.earliest(values)
    values.map { |value| parse(value) }.compact.min
  end

  def self.latest(values)
    values.map { |value| parse(value) }.compact.max
  end
end

# frozen_string_literal: true

# Operator notifications queued by warehouse flows. Messages are
# rendered once, stored in the outbox, and marked sent by the
# delivery job; the cache layer mirrors the pending count.
class NotificationOutbox
  CHANNELS = %w[desk email webhook].freeze

  def initialize(store)
    @store = store
  end

  def enqueue(kind, recipient:, subject:, body:, channel: "desk")
    errors = Validation.errors
    Validation.require_present(errors, "recipient", recipient)
    Validation.require_present(errors, "subject", subject)
    Validation.require_inclusion(errors, "channel", channel, CHANNELS)
    errors.raise_if_any!
    message = {
      id: @store.next_outbox_id, kind: kind.to_s, recipient: recipient,
      subject: subject, body: body, channel: channel, status: "pending"
    }
    @store.outbox << message
    message
  end

  def low_stock_alert(part)
    enqueue(
      "low_stock", recipient: "stock-desk",
      subject: "Low stock for #{part[:sku]}",
      body: "#{part[:sku]} has #{part[:on_hand]} units in zone #{part[:zone]}."
    )
  end

  def expiry_alert(row)
    enqueue(
      "expiry", recipient: "stock-desk",
      subject: "Lot #{row[:lot_id]} expires soon",
      body: "#{row[:sku]} lot #{row[:lot_id]} holds #{row[:quantity]} units until #{row[:expires_on]}."
    )
  end

  def pending
    @store.outbox.select { |message| message[:status] == "pending" }
  end

  def pending_count
    pending.size
  end

  def mark_sent(id)
    message = @store.outbox.find { |row| row[:id] == id }
    raise KeyError, "unknown outbox message #{id}" if message.nil?

    message[:status] = "sent"
    message
  end

  def drain(limit = 50)
    batch = pending.first(limit)
    batch.each { |message| message[:status] = "sent" }
    batch
  end

  def by_kind(kind)
    @store.outbox.select { |message| message[:kind] == kind.to_s }
  end

  def summary
    {
      "pending" => pending_count,
      "sent" => @store.outbox.count { |message| message[:status] == "sent" },
      "kinds" => @store.outbox.map { |message| message[:kind] }.uniq.sort
    }
  end
end

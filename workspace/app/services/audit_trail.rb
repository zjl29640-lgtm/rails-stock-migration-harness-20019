# frozen_string_literal: true

require "digest"
require "json"

# Append only operations log. Every receiving, counting, return, and
# reservation event lands here with a digest chained to the previous
# entry so gaps in the record are visible during review.
class AuditTrail
  def initialize(store)
    @store = store
  end

  def record(event_type, actor:, subject:, details: {})
    entry = {
      sequence: @store.audit_events.size + 1,
      event_type: event_type.to_s, actor: actor.to_s,
      subject: subject.to_s, details: details,
      previous_digest: last_digest
    }
    entry[:digest] = digest_for(entry)
    @store.audit_events << entry
    entry
  end

  def last_digest
    last = @store.audit_events.last
    last ? last[:digest] : "genesis"
  end

  def digest_for(entry)
    payload = JSON.generate(
      [entry[:sequence], entry[:event_type], entry[:actor],
       entry[:subject], entry[:details], entry[:previous_digest]]
    )
    Digest::SHA256.hexdigest(payload)
  end

  def verify_chain
    previous = "genesis"
    @store.audit_events.each do |entry|
      return false unless entry[:previous_digest] == previous
      return false unless entry[:digest] == digest_for(entry)

      previous = entry[:digest]
    end
    true
  end

  def for_subject(subject)
    @store.audit_events.select { |entry| entry[:subject] == subject.to_s }
  end

  def by_type(event_type)
    @store.audit_events.select { |entry| entry[:event_type] == event_type.to_s }
  end

  def by_actor(actor)
    @store.audit_events.select { |entry| entry[:actor] == actor.to_s }
  end

  def recent(limit = 20)
    @store.audit_events.last(limit).reverse
  end

  def count_by_type
    counts = Hash.new(0)
    @store.audit_events.each { |entry| counts[entry[:event_type]] += 1 }
    counts
  end

  def summary
    {
      "events" => @store.audit_events.size,
      "chain_valid" => verify_chain,
      "by_type" => count_by_type.transform_keys(&:to_s)
    }
  end
end

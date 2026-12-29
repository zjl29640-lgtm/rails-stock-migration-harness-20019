# frozen_string_literal: true

# Migration stub shipped with the starting workspace. The candidate
# implements a reversible backfill from integer status_code values to
# named states, quarantining rows whose code has no mapping instead
# of guessing, and reporting stored totals that disagree with the
# pricing rule.
class AddNamedStatusToOrders
  def self.up(_store)
    { migrated: 0, quarantined: [], total_mismatches: [] }
  end

  def self.down(_store)
    { restored: 0, quarantined: [] }
  end
end

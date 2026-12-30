# frozen_string_literal: true

# Status migration entrypoint. The up and down methods currently
# report empty counts and leave order rows unchanged.
class AddNamedStatusToOrders
  def self.up(_store)
    { migrated: 0, quarantined: [], total_mismatches: [] }
  end

  def self.down(_store)
    { restored: 0, quarantined: [] }
  end
end

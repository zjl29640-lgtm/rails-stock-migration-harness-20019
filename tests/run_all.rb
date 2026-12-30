# frozen_string_literal: true

# Full behaviour suite entrypoint used by the compose verify
# service and by eval_logs/run_verify.sh staging runs.

require_relative "test_pricing"
require_relative "test_migration"
require_relative "test_reservation"
require_relative "test_contract"
require_relative "test_operations"
require_relative "test_live_integration"
require_relative "test_compliance"

exit DepotTest.run

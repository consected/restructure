# frozen_string_literal: true

# One row per running delayed_job worker process, refreshed by heartbeats.
# See DelayedJobProcesses for how rows are written and read.
class DelayedJobProcess < ActiveRecord::Base
end

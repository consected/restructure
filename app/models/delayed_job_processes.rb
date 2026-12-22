# frozen_string_literal: true

require 'socket'

# Tracks the delayed_job worker processes running on this server, so the admin pages can show
# the workers available and the queues each one serves. A worker writes one row when it starts,
# refreshes it with heartbeats and deletes it on exit. A row without a recent heartbeat is not live.
class DelayedJobProcesses
  DEFAULT_LIVE_WINDOW = 1.minute
  DEFAULT_HEARTBEAT_INTERVAL = 15.seconds

  class << self
    attr_writer :live_window

    def live_window
      @live_window ||= DEFAULT_LIVE_WINDOW
    end

    def heartbeat_interval
      [live_window.to_f / 3, DEFAULT_HEARTBEAT_INTERVAL.to_f].min.seconds
    end

    # Records a worker, replacing any row for the same worker_id, and deletes rows that have gone stale
    def register(**attributes)
      safely do
        prune_stale
        # Registration writes no validated attributes, so skipping validations here is intentional
        # rubocop:disable-next Rails/SkipsModelValidations
        DelayedJobProcess.upsert(attributes.merge(last_heartbeat_at: Time.current), unique_by: :worker_id)
      end
    end

    # Refreshes a worker's heartbeat, registering it again if its row has been deleted
    def heartbeat(**attributes)
      safely do
        ActiveRecord::Base.connection_pool.with_connection do
          scope = DelayedJobProcess.where(worker_id: attributes[:worker_id])
          # rubocop:disable-next Rails/SkipsModelValidations
          updated = scope.update_all(last_heartbeat_at: Time.current)
          register(**attributes) if updated.zero?
        end
      end
    end

    def unregister(worker_id:)
      safely { DelayedJobProcess.where(worker_id:).delete_all }
    end

    # Returns live workers, ordered by hostname and pid
    def live_workers
      safely([]) do
        live_scope.order(:hostname, :pid).map do |process|
          process.attributes.slice('worker_id', 'hostname', 'pid', 'queues', 'started_at')
        end
      end
    end

    def count
      safely(0) { live_scope.count }
    end

    # Builds the process metadata reported by the current delayed_job worker.
    def current_worker_attributes
      hostname = begin
        Socket.gethostname
      rescue SocketError
        'unknown'
      end

      {
        worker_id: "#{hostname}:#{Process.pid}",
        hostname: hostname,
        pid: Process.pid,
        queues: Array(Delayed::Worker.queues),
        started_at: Time.current
      }
    end

    private

    def live_scope
      DelayedJobProcess.where.not(last_heartbeat_at: ..(Time.current - live_window))
    end

    def prune_stale
      DelayedJobProcess.where(last_heartbeat_at: ..(Time.current - live_window)).delete_all
    end

    def safely(fallback = nil)
      yield
    rescue StandardError => e
      begin
        Rails.logger.warn("Delayed job process reporting failed: #{e.class}: #{e.message}")
      rescue StandardError
        nil
      end
      fallback
    end
  end
end

# frozen_string_literal: true

require 'digest'
require 'securerandom'
require 'socket'

class DelayedJobProcesses
  DEFAULT_LIVE_WINDOW = 1.minute
  DEFAULT_HEARTBEAT_INTERVAL = 15.seconds

  class << self
    attr_writer :store

    def store
      @store ||= MemcachedStore.new(live_window: live_window)
    end

    def live_window
      @live_window ||= DEFAULT_LIVE_WINDOW
    end

    def live_window=(value)
      @live_window = value
      @store = nil
    end

    def heartbeat_interval
      [live_window.to_f / 3, DEFAULT_HEARTBEAT_INTERVAL.to_f].min.seconds
    end

    def reset_store!
      @store = nil
    end

    # Registers a worker through the configured storage adapter.
    def register(**attributes)
      safely { store.register(**attributes) }
    end

    # Updates a worker's last-seen time through the configured storage adapter.
    def heartbeat(**attributes)
      safely { store.heartbeat(**attributes) }
    end

    # Removes a worker through the configured storage adapter.
    def unregister(**attributes)
      safely { store.unregister(**attributes) }
    end

    # Returns workers whose last heartbeat is within the configured live window.
    def live_workers
      safely([]) { store.live_workers }
    end

    # Returns the number of workers currently considered live.
    def count
      safely(0) { store.count }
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

  class MemcachedStore
    INDEX_KEY = 'delayed_job_processes:index'
    INDEX_LOCK_KEY = 'delayed_job_processes:index_lock'
    INDEX_LOCK_EXPIRY = 5.seconds
    INDEX_LOCK_TIMEOUT = 1.second
    INDEX_EXPIRY_MULTIPLIER = 2
    LOCK_RETRY_DELAY = 0.01

    def initialize(cache: Rails.cache, live_window: DelayedJobProcesses.live_window, clock: -> { Time.current })
      @cache = cache
      @live_window = live_window
      @clock = clock
    end

    # Writes a worker record and adds the process ID to the shared index.
    def register(worker_id:, hostname:, pid:, queues:, started_at: @clock.call)
      worker_id = worker_id.to_s
      record = {
        'worker_id' => worker_id,
        'hostname' => hostname,
        'pid' => pid,
        'queues' => Array(queues),
        'started_at' => started_at,
        'last_heartbeat_at' => @clock.call
      }

      write_worker(worker_id, record)
      add_worker_id(worker_id)
      prune_index_safely
      record
    end

    # Refreshes last-seen time, recovering an evicted record from supplied metadata.
    def heartbeat(worker_id:, **attributes)
      worker_id = worker_id.to_s
      record = @cache.read(worker_key(worker_id))
      return register(worker_id: worker_id, **attributes) unless record

      record['last_heartbeat_at'] = @clock.call
      write_worker(worker_id, record)
      add_worker_id(worker_id)
      record
    end

    # Deletes a worker record and removes its ID from the shared index.
    def unregister(worker_id:)
      worker_id = worker_id.to_s
      @cache.delete(worker_key(worker_id))

      with_index_lock do
        worker_ids = indexed_worker_ids - [worker_id]
        write_index(worker_ids)
      end
    end

    # Lists worker records that have recently refreshed their heartbeat.
    def live_workers
      worker_ids = indexed_worker_ids
      now = @clock.call
      workers = worker_ids.filter_map do |worker_id|
        record = @cache.read(worker_key(worker_id))
        record if live_record?(record, now)
      end

      prune_index_safely if workers.size != worker_ids.size
      workers.sort_by { |worker| [worker['hostname'].to_s, worker['pid'].to_i] }
    end

    # Counts workers returned by #live_workers.
    def count
      live_workers.size
    end

    private

    def write_worker(worker_id, record)
      @cache.write(worker_key(worker_id), record, expires_in: @live_window)
    end

    def worker_key(worker_id)
      digest = Digest::SHA256.hexdigest(worker_id)
      "delayed_job_processes:worker:#{digest}"
    end

    def indexed_worker_ids
      Array(@cache.read(INDEX_KEY))
    end

    def add_worker_id(worker_id)
      with_index_lock do
        worker_ids = indexed_worker_ids
        worker_ids << worker_id unless worker_ids.include?(worker_id)
        write_index(worker_ids)
      end
    end

    def write_index(worker_ids)
      if worker_ids.empty?
        @cache.delete(INDEX_KEY)
      else
        @cache.write(
          INDEX_KEY,
          worker_ids,
          expires_in: @live_window * INDEX_EXPIRY_MULTIPLIER
        )
      end
    end

    def prune_index_safely
      prune_index
    rescue StandardError => e
      begin
        Rails.logger.warn("Delayed job process reporting failed: #{e.class}: #{e.message}")
      rescue StandardError
        nil
      end
    end

    def prune_index
      with_index_lock do
        current_worker_ids = indexed_worker_ids
        now = @clock.call
        current_live_worker_ids = current_worker_ids.select do |worker_id|
          live_record?(@cache.read(worker_key(worker_id)), now)
        end
        write_index(current_live_worker_ids) if current_live_worker_ids != current_worker_ids
      end
    end

    def live_record?(record, now)
      record && record['last_heartbeat_at'] && now - record['last_heartbeat_at'] <= @live_window
    end

    def with_index_lock
      lock_token = SecureRandom.uuid
      deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + INDEX_LOCK_TIMEOUT.to_f
      acquired = false

      until acquired
        acquired = @cache.write(
          INDEX_LOCK_KEY,
          lock_token,
          expires_in: INDEX_LOCK_EXPIRY,
          unless_exist: true
        )
        unless acquired || Process.clock_gettime(Process::CLOCK_MONOTONIC) < deadline
          raise 'Timed out acquiring delayed job process index lock'
        end

        sleep(LOCK_RETRY_DELAY) unless acquired
      end

      yield
    # Memcached has no compare-and-delete; a release race can lose one index update, repaired by heartbeats and pruning.
    ensure
      @cache.delete(INDEX_LOCK_KEY) if acquired && @cache.read(INDEX_LOCK_KEY) == lock_token
    end
  end
end

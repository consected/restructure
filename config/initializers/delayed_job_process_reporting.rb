# frozen_string_literal: true

unless Rails.env.test?
  class DelayedJobProcessReportingPlugin < Delayed::Plugin
    callbacks do |lifecycle|
      lifecycle.around(:execute) do |_worker, &block|
        worker_id = nil
        heartbeat_thread = nil

        begin
          attributes = DelayedJobProcesses.current_worker_attributes
          worker_id = attributes[:worker_id]
          DelayedJobProcesses.register(**attributes)

          heartbeat_thread = Thread.new do
            loop do
              sleep(DelayedJobProcesses.heartbeat_interval)
              DelayedJobProcesses.heartbeat(**attributes)
            end
          end
        rescue StandardError => e
          begin
            Rails.logger.warn("Delayed job process reporting failed: #{e.class}: #{e.message}")
          rescue StandardError
            nil
          end
        end

        begin
          block.call
        ensure
          if heartbeat_thread
            heartbeat_thread.kill
            heartbeat_thread.join
          end
          DelayedJobProcesses.unregister(worker_id: worker_id) if worker_id
        end
      end
    end
  end

  Delayed::Worker.plugins << DelayedJobProcessReportingPlugin
end

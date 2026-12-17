# frozen_string_literal: true

unless Rails.env.test?
  class DelayedJobProcessReportingPlugin < Delayed::Plugin
    callbacks do |lifecycle|
      lifecycle.around(:execute) do |_worker, &block|
        attributes = DelayedJobProcesses.current_worker_attributes
        worker_id = attributes[:worker_id]
        DelayedJobProcesses.register(**attributes)

        heartbeat_thread = Thread.new do
          loop do
            sleep(DelayedJobProcesses.heartbeat_interval)
            DelayedJobProcesses.heartbeat(**attributes)
          end
        end

        begin
          block.call
        ensure
          heartbeat_thread.kill
          heartbeat_thread.join
          DelayedJobProcesses.unregister(worker_id: worker_id)
        end
      end
    end
  end

  Delayed::Worker.plugins << DelayedJobProcessReportingPlugin
end

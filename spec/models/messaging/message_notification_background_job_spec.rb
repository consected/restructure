# frozen_string_literal: true

# Verify a message notification finds the background job that processes it, and only its own job,
# so notification 12 is not matched by a job for notification 123.
require 'rails_helper'

RSpec.describe Messaging::MessageNotification do
  def notification_with_id(id)
    described_class.new.tap { |notification| notification.id = id }
  end

  def create_job_for(notification)
    handler = <<~YAML
      --- !ruby/object:ActiveJob::QueueAdapters::DelayedJobAdapter::JobWrapper
      job_data:
        job_class: HandleMessageNotificationJob
        arguments:
        - _aj_globalid: #{notification.to_global_id}
    YAML

    Delayed::Job.create!(handler:, run_at: 1.hour.from_now)
  end

  describe '#background_job' do
    it 'returns the delayed job that references this notification' do
      notification = notification_with_id(12)
      job = create_job_for(notification)

      expect(notification.background_job).to eq(job)
    end

    it 'does not match a job for a notification whose id starts with the same digits' do
      create_job_for(notification_with_id(123))

      expect(notification_with_id(12).background_job).to be_nil
    end

    it 'returns nil when no job references this notification' do
      expect(notification_with_id(12).background_job).to be_nil
    end
  end
end

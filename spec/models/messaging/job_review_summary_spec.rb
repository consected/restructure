# frozen_string_literal: true

# Specs for queue, failure, pending, and locked job summary data.
require 'rails_helper'

RSpec.describe Messaging::JobReview do
  describe '.summary' do
    it 'counts all jobs and separates failed and pending jobs' do
      Delayed::Job.create!(handler: 'pending job', run_at: 1.hour.from_now)
      Delayed::Job.create!(handler: 'failed job', run_at: 1.hour.from_now, failed_at: Time.current)
      Delayed::Job.create!(handler: 'locked job', run_at: 1.hour.from_now, locked_at: Time.current)
      Delayed::Job.create!(
        handler: 'failed locked job',
        run_at: 1.hour.from_now,
        locked_at: Time.current,
        failed_at: Time.current
      )

      summary = described_class.summary

      expect(summary[:queue_length]).to eq(4)
      expect(summary[:failed_count]).to eq(2)
      expect(summary[:pending_count]).to eq(1)
    end

    it 'counts locked jobs that have not failed' do
      Delayed::Job.create!(handler: 'locked job', run_at: 1.hour.from_now, locked_at: Time.current)
      Delayed::Job.create!(
        handler: 'failed locked job',
        run_at: 1.hour.from_now,
        locked_at: Time.current,
        failed_at: Time.current
      )
      Delayed::Job.create!(handler: 'unlocked job', run_at: 1.hour.from_now)

      expect(described_class.summary[:locked_count]).to eq(1)
    end
  end
end

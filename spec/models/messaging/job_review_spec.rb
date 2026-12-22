# frozen_string_literal: true

require 'rails_helper'

# Verify rerunning a failed job clears its failure and lock state for delayed_job.
RSpec.describe Messaging::JobReview do
  describe '#rerun!' do
    it 'resets the failed job state and saves it' do
      job = described_class.create!(
        handler: "--- !ruby/object:RecurringBatchTask\n",
        run_at: 1.hour.ago,
        attempts: 4,
        failed_at: 1.hour.ago,
        locked_at: 30.minutes.ago,
        last_error: 'Previous failure',
        locked_by: 'worker'
      )

      job.rerun!

      expect(job.reload).to have_attributes(
        attempts: 0,
        failed_at: nil,
        locked_at: nil,
        last_error: nil,
        locked_by: nil
      )
    end

    it 'does not reset a job that another admin has already rerun and a worker has picked up' do
      job = described_class.create!(
        handler: "--- !ruby/object:RecurringBatchTask\n",
        run_at: 1.hour.ago,
        failed_at: 1.hour.ago
      )
      stale_copy = described_class.find(job.id)
      described_class.find(job.id).rerun!
      described_class.find(job.id).update!(locked_at: Time.current, locked_by: 'worker:1')

      expect(stale_copy.rerun!).to be false
      expect(job.reload).to have_attributes(locked_by: 'worker:1')
      expect(job.locked_at).to be_present
    end
  end
end

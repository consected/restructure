# frozen_string_literal: true

module Messaging
  class JobReview < Delayed::Job
    ValidQueues = %w[default nfs_store_process recurring-tasks redcap batch].freeze

    scope :limited_index, -> { limit 100 }
    scope :all_failed, -> { where.not(failed_at: nil) }
    scope :locked_not_failed, -> { where.not(locked_at: nil).where(failed_at: nil) }

    attr_accessor :disabled, :admin_id

    after_save :delete_job, if: -> { queue == 'delete' }

    # @return [Hash] queue counts and jobs locked without a failure
    def self.summary
      {
        queue_length: count,
        failed_count: all_failed.count,
        pending_count: where(failed_at: nil, locked_at: nil).count,
        locked_count: locked_not_failed.count
      }
    end

    #
    # Restart all the failed jobs in the current scope
    # @return [Integer] - number of jobs restarted
    def self.restart_failed_jobs!
      res = 0
      all_failed.each do |job|
        res += 1 if job.rerun!
      end

      res
    end

    # Reset a failed job so delayed_job can pick it up again. The row is locked and re-checked as
    # failed, so a stale copy of a job that was already rerun (and possibly picked up) is left alone.
    # @return [Boolean] true if this call reset the job
    def rerun!
      with_lock do
        next false unless failed?

        update! attempts: 0, failed_at: nil, locked_at: nil, last_error: nil, locked_by: nil
        true
      end
    end

    #
    # Delete all the failed jobs in the current scope
    # @return [Integer] - number of jobs deleted
    def self.delete_failed_jobs!
      jobs = all_failed
      res = 0
      jobs.each do |job|
        next unless job.failed?

        job.delete
        res += 1
      end

      res
    end

    def current_admin=(admin)
      # Accept anything
    end

    #
    # Provide a mechanism for deleting jobs that have failed permanently (for example)
    # If the queue is set to "delete" after saving, delete this
    def delete_job
      delete
    end
  end
end

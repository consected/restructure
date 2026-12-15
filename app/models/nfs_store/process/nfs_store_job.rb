# frozen_string_literal: true

module NfsStore
  module Process
    # Superclass for jobs to inherit from
    class NfsStoreJob < ActiveJob::Base
      # Keep pre-7.2 behaviour: enqueue immediately, not deferred until after
      # transaction commit. Tracking: issue #1296.
      self.enqueue_after_transaction_commit = :never

      attr_accessor :provider_job, :orig_cf_user, :orig_cf_user_app_type_id
      attr_writer :job

      def log(txt)
        puts txt unless Rails.env.test?
      end

      def job
        @job || self
      end

      #
      # Get a usable, configured instance of the ProcessHandler
      # @return [ProcessHandler]
      def job_process_handler
        @job_process_handler ||= NfsStore::Process::ProcessHandler.new(job_container_file, job_call_options)
      end

      #
      # Simply return the appropriate call_options from the job
      # @return [Hash]
      def job_call_options
        job.arguments[3]
      end

      #
      # Container file from job
      # @return [NfsStore::Manage::ContainerFile]
      def job_container_file
        job.arguments.first
      end

      def prevent_next_job?
        !!@prevent_next_job
      end

      def prevent_next_job!
        @prevent_next_job = true
      end

      #
      # Do not run the next job if the call_options specifies
      # @return [Boolean]
      def do_not_run_job_after?
        # puts "do not run job after? #{job_call_options[:do_not_run_job_after]} || #{prevent_next_job?}"
        job_call_options[:do_not_run_job_after] || prevent_next_job?
      end

      #
      # Set the current_user in the supplied container_file. If the #user of the container_file
      # is no longer active, or has no nfs_store group roles, use the Batch User instead,
      # setting it to the in_app_type_id app.
      # @see ProcessHandler#setup_container_file_current_user
      # @param [NfsStore::Manage::ContainerFile] container_file
      # @param [Integer] in_app_type_id - id of the Admin::AppType for the Batch User if needed
      # @return [User] the current_user set on the container_file
      def setup_container_file_current_user(container_file, in_app_type_id, &)
        self.orig_cf_user = container_file.user
        self.orig_cf_user_app_type_id = orig_cf_user&.app_type_id
        cf_user = ProcessHandler.setup_container_file_current_user(container_file, in_app_type_id)
        return unless block_given?

        begin
          yield(cf_user)
        ensure
          restore_container_file_current_user(container_file)
        end
      end

      #
      # Restore the original user app_type_id for the container_file user if it was changed
      # @param [NfsStore::Manage::ContainerFile] container_file
      def restore_container_file_current_user(container_file)
        cf_user = container_file.user
        return unless orig_cf_user == cf_user
        return if orig_cf_user_app_type_id == cf_user.app_type_id

        cf_user.effective_app_type_id = orig_cf_user_app_type_id
      end

      #
      # Handle flow control through enqueue callbacks
      # A Proc passed to *skip_if* allows live calculation of whether the
      # job should actually be enqueued. If it is, then it is just queued on the backend
      # for later processing. If not, then we attempt to enqueue the next job in the processing list.
      # After actually performing the job, the next job in the processing list is enqueued
      # unless options (3rd argument in the job call) set {do_not_run_job_after: true} indicating
      # this job was a one-off request.
      # @param [String] name is the name of the job
      # @param [Proc] skip_if a lambda that is called to decide if a job should be skipped
      def self.flow_control(name, skip_if: nil)
        # Check whether the job should be enqueued or just skipped
        around_enqueue do |job, block|
          self.job = job
          if skip_if&.call(job_container_file)
            next if do_not_run_job_after?

            job_process_handler.run_next_job_after name
          else
            block.call
          end
        end

        around_perform do |job, block|
          self.job = job
          block.call
          puts "Job #{name} successful" unless Rails.env.test?
          next if do_not_run_job_after?

          job_process_handler.run_next_job_after name
        rescue Exception, StandardError, FsException, FphsException => e
          begin
            msg = "Job #{name} failed for file #{job_container_file} : #{e} : #{job}"
            puts msg unless Rails.env.test?
            Rails.logger.warn msg
            Rails.logger.warn e.short_string_backtrace
            NfsStore::Process::ProcessHandler.set_container_file_statuses "failed: #{name}", job_container_file
            job_process_handler.clear_processing_flags
            ApplicationJob.notify_failure job, e
          rescue Exception, StandardError, FsException, FphsException => e2
            msg = "Job #{name} failed in rescue: #{e2} : #{job}"
            puts msg
            Rails.logger.warn msg
            Rails.logger.error e.backtrace.join("\n")
            ApplicationJob.notify_failure job, e
          end
          raise
        end
      end
    end
  end
end

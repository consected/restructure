# frozen_string_literal: true

class HandleBatchJob < ApplicationJob
  queue_as :batch

  #
  # Run the batch trigger for the specified dynamic definition (e.g. DynamicModel definition record)
  # as a job.
  # @param [String] dynamic_def - class name, one of ActivityLog, DynamicModel, ExternalIdentifier
  # @param [Integer|nil] limit - max records to process
  # @param [User|nil] user - force user to use for processing records
  # @param [Admin::AppType|Integer|nil] app_type - force user to use an app type
  #   rather than the current app type set in the record
  def perform(dynamic_def, limit: nil, user: nil, app_type: nil)
    if app_type
      user ||= User.use_batch_user(app_type)
      app_type_id = app_type.is_a?(Admin::AppType) ? app_type.id : app_type
      if user
        user.effective_app_type_id = app_type_id
        raise FphsException, "User #{user.id} cannot use app type #{app_type_id}" unless user.app_type_valid?
      end
    end
    dynamic_def_class = dynamic_def.constantize
    dynamic_def_class.trigger_batch_now(limit: limit, alt_user: user)
  end
end

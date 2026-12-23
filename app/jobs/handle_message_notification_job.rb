# frozen_string_literal: true

# Queue a background message notification job, either email or sms
class HandleMessageNotificationJob < ApplicationJob
  # retry_on FphsException
  queue_as :default

  def perform(message_notification, for_item: nil, on_complete_config: nil, alt_batch_user: nil,
              alt_batch_user_app_type_id: nil, ignore_no_recipients: nil, no_tracker_entry: nil,
              require_email_sent: nil)
    Rails.logger.info "Performing job on #{message_notification.inspect}"
    alt_batch_user.effective_app_type_id = alt_batch_user_app_type_id if alt_batch_user && alt_batch_user_app_type_id
    message_notification.handle_notification_now logger: Delayed::Worker.logger,
                                                 for_item:,
                                                 on_complete_config:,
                                                 alt_batch_user:,
                                                 ignore_no_recipients:,
                                                 no_tracker_entry:,
                                                 require_email_sent:
  end
end

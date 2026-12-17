module DynamicModelExtension
  module ZeusBulkMessageRecipient

    extend ActiveSupport::Concern

    included do
      has_one :zeus_bulk_message_status
    end

    class_methods do

      def extension_setup
      end

    end

    def send_status

      return "not sent" unless self.response

      got_message_id = self.response.match(/.+"aws_sns_sms_message_id".+/)
      got_error = self.response.scan(/"error": "([^"]+)"+/)&.first&.first

      if got_message_id
        strec = zeus_bulk_message_status
        strec&.status || 'sent'
      elsif got_error
        return got_error
      else
        "sent"
      end

    end

    def received?
      zeus_bulk_message_status&.status
    end

    # @return [Boolean|Nil] returns :
    # => nil if not yet sent
    # => false if send was successful or something failed but does not allow a retry
    # => true if we failed for a retriable reason
    def can_retry?
      return unless self.response
      zeus_bulk_message_status&.can_retry?
    end

    def set_response(current_user, response)
      # The recipient update may run in a background job some time after
      # the bulk message was scheduled. If the user has switched to a
      # different app type since scheduling, their current app_type will
      # not grant edit access to this table and check_can_save will raise
      # FphsException. Run the update in the bulk message app context
      # without changing the user's saved or effective app type. See issue #1129.
      bulk_msg_app = Settings.bulk_msg_app
      if current_user && bulk_msg_app
        current_user.with_app_type(bulk_msg_app) { update_response(current_user, response) }
      else
        update_response(current_user, response)
      end
    end

    private

    def update_response(current_user, response)
      self.class.transaction do
        update!(current_user: current_user, response: response)
        # A retry should mark its status for refreshing.
        zbms = zeus_bulk_message_status
        zbms&.update!(status: 'retrying', current_user: current_user)
      end
    end

  end
end

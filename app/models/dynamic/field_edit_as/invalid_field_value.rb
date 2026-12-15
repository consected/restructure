# frozen_string_literal: true

module Dynamic
  module FieldEditAs
    #
    # Raised when a value submitted for a field cannot be translated into a value that can be persisted.
    # The message is for logs. The user_message is shown against the field in the edit form.
    class InvalidFieldValue < FphsException
      attr_reader :user_message

      def initialize(message, user_message: nil)
        super(message)
        @user_message = user_message || message
      end
    end
  end
end

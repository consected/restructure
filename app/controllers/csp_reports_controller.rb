# frozen_string_literal: true

# Controller to handle Content Security Policy violation reports.
# CSP reports are sent automatically by the browser when a policy violation is detected.
# Since these are browser-initiated background requests (not user actions),
# they must not extend the user's session timeout.
class CspReportsController < ApplicationController
  # Skip session tracking so CSP reports don't reset the Devise inactivity timer.
  # This must run before any authentication callbacks that trigger Warden's after_set_user hook
  # (e.g., log_access_for_current_user calling current_user).
  prepend_before_action :skip_session_tracking
  skip_before_action :check_temp_passwords
  skip_before_action :verify_authenticity_token

  MAX_LOGGED_BYTES = 2_000

  # The endpoint is unauthenticated, so read at most MAX_LOGGED_BYTES and remove characters
  # that could forge log lines. Query strings are removed from URLs, since they can carry
  # reset password tokens.
  def create
    body = request.body.read(MAX_LOGGED_BYTES).to_s.b.force_encoding(Encoding::UTF_8).scrub
    body = body.gsub(/[[:cntrl:]]/, ' ').gsub(%r{(https?://[^\s"?]+)\?[^\s"]*}) { Regexp.last_match(1) }
    Rails.logger.warn("CSP Violation: #{body}")
    head :no_content
  end

  private

  # Prevent CSP reports from resetting session last_request_at.
  # Without this, automatic browser CSP reports keep the session alive
  # indefinitely, preventing Devise's timeoutable from ever timing out.
  def skip_session_tracking
    request.env['devise.skip_trackable'] = true
  end

  def no_action_log
    true
  end
end

# frozen_string_literal: true

# Be sure to restart your server when you modify this file.

# Define an application-wide content security policy.
# See the Securing Rails Applications Guide for more information:
# https://guides.rubyonrails.org/security.html#content-security-policy-header

Rails.application.configure do
  config.content_security_policy do |policy|
    policy.default_src :self, :https
    policy.font_src    :self, :https, :data
    policy.img_src     :self, :https, :data
    policy.object_src  :none
    policy.script_src  :self, :https, :unsafe_eval # , :strict_dynamic
    policy.style_src   :self, :https, :unsafe_inline
    # Explicit CSP Level 3 directives for inline styles on elements
    policy.style_src_attr  :unsafe_inline
    policy.style_src_elem  :self, :https, :unsafe_inline
    # Script elements require nonces with strict-dynamic to allow AJAX-loaded scripts
    policy.script_src_elem :self, :https, :strict_dynamic
    # Specify URI for violation reports
    policy.report_uri '/csp-violation-report-endpoint'
  end

  # Signed-in visitors use their session id, which keeps browser-cached pages valid.
  # Anonymous visitors get a per-request nonce, so a stale session cookie cannot make it stable.
  # Reading the session loads it, and Rails then commits it. This is only acceptable because
  # controllers already load the session for these responses, so do not write to it here.
  Rails.application.config.content_security_policy_nonce_generator = lambda { |request|
    unless request
      Rails.logger.warn "No request set for content_security_policy_nonce_generator\n" \
                        "#{ExceptionExtensions.short_string_backtrace(caller)}"

      return ''
    end
    session = request.session
    signed_in = session['warden.user.user.key'].present? || session['warden.user.admin.key'].present?
    session_id = session.id.to_s
    signed_in && session_id.present? ? session_id : SecureRandom.base64(16)
  }
  config.content_security_policy_nonce_directives = %w[script-src script-src-elem]

  # Report violations without enforcing the policy.
  # Set to false to enforce CSP and block violations
  config.content_security_policy_report_only = true
end

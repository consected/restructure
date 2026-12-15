# frozen_string_literal: true

# During initialization, reopen various Devise classes to enforce specific features, without
# having to make changes directly to Devise code.

# Admins usually need to have logged in as a user to gain access to the admin panel login page.
# Prevent curious browsers and bots guessing URL to get at the admin login page.
# Preferably set a random string shared with a limited number of users, allowing login
# without previously having logged in as a user, using a URL like:
# server.dns/admins/sign_in?secure_entry=access-admin
SecureAdminEntry = ENV['FPHS_SECURE_ADMIN_ENTRY'] || 'access-admin'

Rails.application.config.to_prepare do
  DeviseController.send('before_action',
                        lambda {
                          if request.path.start_with?('/admins/sign_in') &&
                              !current_admin &&
                              !current_user &&
                              params[:secure_entry] != SecureAdminEntry

                            flash[:info] = 'you must be logged in as a user to access this page'
                            redirect_to('/users/sign_in?redirect_from_secure=true')
                          end
                        })

  # For two factor authentication
  DeviseController.send('before_action',
                        lambda {
                          devise_parameter_sanitizer.permit(:sign_in, keys: [:otp_attempt])
                        })

  # Handle delivery of new 2FA token configuration
  DeviseController.send('before_action',
                        lambda {
                          @resource = resource_name == :user ? current_user : current_admin
                          return unless @resource

                          @resource_name = @resource.class.name.downcase

                          return if controller_name == 'registrations' && action_name.in?(['show_otp', 'test_otp'])
                          return if controller_name == 'sessions' && action_name == 'destroy'
                          return unless @resource.two_factor_setup_required?

                          # The user hasn't completed the required OTP setup so go to the setup page
                          redirect_to "/#{@resource_name.pluralize}/show_otp"
                        })

  DeviseController.send(:define_method, :show_otp) do
    redirect_to('/') && return unless signed_in?

    @resource = resource_name == :user ? current_user : current_admin
    @resource_name = @resource.class.name.downcase
    redirect_to('/') && return unless @resource.two_factor_setup_required?

    # Generate OTP secret if not already present (e.g. user was created when 2FA was disabled).
    # Do NOT auto-regenerate if otp_secret decryption failed — this means the column has
    # corrupt data, not a missing secret. The user must be redirected away and an admin
    # must reset 2FA via the admin panel.
    if @resource.otp_secret_decryption_failed?
      sign_out @resource
      flash[:alert] = I18n.t('devise.failure.otp_secret_invalid')
      redirect_to '/'
      return
    end

    unless @resource.otp_secret.present?
      @resource.otp_secret = @resource.class.generate_otp_secret
      @resource.otp_required_for_login = false
      @resource.new_two_factor_auth_code = true
      @resource.save!
    end
  end

  DeviseController.send(:define_method, :test_otp) do
    redirect_to('/') && return unless signed_in?

    @resource = resource_name == :user ? current_user : current_admin
    @resource_name = @resource.class.name.downcase

    code = params[:otp_attempt]

    res = @resource.validate_one_time_code code

    if res
      otp_return_to = session.delete("#{resource_name}_app_type_return_to")
      redirect_to otp_return_to || stored_location_for(resource_name) || after_sign_in_path_for(@resource)
    else
      flash[:notice] = 'Two-Factor Authentication Code was incorrect. Wait for the code on your authenticator app to change, then try again.'
      redirect_to "/#{@resource_name.pluralize}/show_otp"
    end
  end

  Devise::SessionsController.send(:after_action) do
    record = resource

    flash.discard if action_name == 'destroy'
    session.delete("#{resource_name}_app_type_return_to") if record && !record.two_factor_setup_required?

    if record&.id && record.password_expiring_soon?
      pe = record.password_expiring_soon?
      if pe > 0
        m = "Your password will expire in #{pe} #{'day'.pluralize(pe)}. Change your password to avoid being locked out of your account."
      else
        m = 'Your password will expire in less than a day. Change your password to avoid being locked out of your account.'
      end
      flash[:notice] = m
    end
  end

  Warden::Manager.send(:after_authentication) do |record, warden, options|
    if record.respond_to?(:need_change_password?) && record.need_change_password?
      scope = options[:scope]
      warden.logout(scope)
      msg = if Settings::AllowUsersToRegister
              'Click the "Forgotten password or trouble logging in?" link on the login page to reset your account login.'
            else
              'Your password has expired. Contact the administrator to reset your account.'
            end
      throw(:warden, scope:, reason: 'Your password has expired.', message: msg)
    end
  end

  Warden::Manager.send(:after_authentication) do |record, warden, options|
    if record.respond_to?(:api_access_only?) && record.api_access_only?
      scope = options[:scope]
      warden.logout(scope)
      throw(:warden, scope:, message: 'This account is configured for API access only.')
    end
  end

  Warden::Manager.send(:after_authentication) do |record, warden, options|
    scope = options[:scope]
    mismatch = case scope
               when :admin
                 user = warden.user(:user)
                 user && !User.active.exists?(id: user.id, email: record.email)
               when :user
                 admin = warden.user(:admin)
                 admin && !User.active.exists?(id: record.id, email: admin.email)
               else
                 false
               end
    next unless mismatch

    message_key = scope == :admin ? 'admin_sign_in_user_mismatch' : 'user_sign_in_admin_mismatch'
    message = I18n.t("devise.failure.#{message_key}")
    warden.logout(scope)
    throw(:warden, scope:, message:)
  end

  Warden::Manager.send(:before_failure) do |env|
    # Log failed API authentication attempts
    request = Rack::Request.new(env)
    user_token = ApiTokenHeaderAuth.user_token_from_request(request)
    user_email = ApiTokenHeaderAuth.user_email_from_request(request)
    app_type = env['restructure.app_type_ref']

    # Only log if this appears to be an API request
    if user_token.present? || user_email.present?
      # Strip newlines from user-supplied values to prevent log injection
      safe_email = (user_email || 'not_provided').gsub(/[\r\n]/, '')
      safe_app_type = (app_type || 'not_specified').gsub(/[\r\n]/, '')
      request_path = "#{request.script_name}#{request.path}"
      log_message = "API authentication failed: path=#{request_path}, method=#{request.request_method}, " \
                    "user_email=#{safe_email}, app_type=#{safe_app_type}, " \
                    "reason=#{env['warden.options']&.dig(:reason) || 'unknown'}"
      Rails.logger.warn(log_message)
    end
  end
end

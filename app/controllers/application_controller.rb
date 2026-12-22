# frozen_string_literal: true

class ApplicationController < ActionController::Base
  include ControllerUtils
  include AppExceptionHandler
  include NfsStore::FsExceptionHandler
  include AppConfigurationsHelper
  include NavHandler
  include UserActionLogging

  # Only allow modern browsers supporting webp images, web push,
  # badges, import maps, CSS nesting, and CSS :has.
  allow_browser versions: :modern

  # Prevent CSRF attacks by raising an exception.
  # For APIs, you may want to use :null_session instead.
  protect_from_forgery with: :exception
  before_action :log_access_for_current_user
  before_action :check_temp_passwords
  before_action :prevent_cache
  before_action :setup_navs
  after_action -> { flash.discard }, if: -> { request.xhr? }

  protected

  def class_parent_name
    self.class.name.split('::')[-2] || 'Object'
  end

  def current_email
    return nil unless current_user || current_admin

    (current_user || current_admin).email
  end

  def authenticate_user_or_admin!
    # Evaluate both helpers (not `!current_user && !current_admin`, which short-circuits and
    # skips current_admin whenever current_user is present) so Devise's Timeoutable hook always
    # refreshes last_request_at for the admin scope too. Admins are typically also signed in as
    # a matching user, so without this the admin session's inactivity timer was never refreshed
    # by requests going through this shared gate, causing it to time out during active use - fixes #1345
    signed_in_user = current_user
    signed_in_admin = current_admin
    unless signed_in_user || signed_in_admin
      store_namespaced_auth_location(:user) if request.get? && request.format.html?
      redirect_to namespaced_auth_path(:new_user_session_path)
    end
    true
  end

  def log_access_for_current_user
    current_user.log_access = true if current_user && log_access?
  end

  # If either user or admin has a temp password, force them to change it
  def check_temp_passwords
    return true if request.xhr?

    return true if defined?(ignore_temp_password_for) && ignore_temp_password_for.include?(action_name)

    return true if controller_name.in?(['registrations', 'sessions'])

    if current_user&.has_temp_password?
      redirect_to namespaced_auth_path(:edit_user_registration_path)
    elsif current_admin&.has_temp_password?
      redirect_to namespaced_auth_path(:edit_admin_registration_path)
    end

    true
  end

  private

  def log_access?
    params[:_log_access] == 'true'
  end

  def no_action_log
    false
  end

  # Prefix an app-relative literal redirect while leaving external and unscoped paths unchanged.
  # @param path [String] a local URL or external target
  # @return [String]
  def namespaced_app_path(path)
    return path unless request.script_name.present? && path.is_a?(String) && path.start_with?('/')
    return path if path.start_with?("#{request.script_name}/") || path.start_with?('/app_types/')

    return path if AppTypeNamespaceMiddleware.unscoped_path?(path)

    "#{request.script_name}#{path}"
  end

  # Build a Devise path under the deployment mount point, but outside the app namespace.
  # @param path_helper [Symbol] the Devise route helper to invoke
  # @return [String]
  def namespaced_auth_path(path_helper)
    return public_send(path_helper) unless request.env.key?('restructure.app_type_base_script_name')

    public_send(path_helper, script_name: request.env['restructure.app_type_base_script_name'])
  end

  # Preserve the original namespaced destination for Devise sign-in and MFA return flows.
  # The source and full meanings of these Rack keys are documented on
  # AppTypeNamespaceMiddleware; `original_path` is the full namespaced path,
  # `base_script_name` is the deployment mount prefix, and `original_query` is
  # the unmodified query string.
  # @param scope [Symbol] the Devise scope whose return location should be stored
  # @return [String, nil] the stored location, or nil when the request was not namespaced
  # @note Writes both `<scope>_return_to` and `<scope>_app_type_return_to` session keys.
  def store_namespaced_auth_location(scope)
    original_path = request.env['restructure.app_type_original_path']
    return unless original_path

    base_script_name = request.env['restructure.app_type_base_script_name'].to_s
    query = request.env['restructure.app_type_original_query'].presence
    location = [base_script_name + original_path, query].compact.join('?')
    session["#{scope}_return_to"] = location
    session["#{scope}_app_type_return_to"] = location
  end
end

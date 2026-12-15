# frozen_string_literal: true

#
# Resolves the app type for app-scoped controller requests from the URL namespace.
# `use_app_type` is retained only for an explicit UI switch; token-authenticated API
# requests must carry the app type in `/app_types/:id-or-name/...`.
module AppTypeChange
  extend ActiveSupport::Concern

  included do
    # Navigation reads app-type config and permissions, so build it after resolving the namespace.
    skip_before_action :setup_navs
    before_action :setup_current_app_type
    before_action :setup_navs
  end

  protected

  #
  # Called before all actions in the controller
  def setup_current_app_type
    return unless current_user
    return if namespace_exempt_request?
    return if handled_user_has_no_app_types
    return if handled_ui_app_type_switch
    return if handled_missing_app_type_namespace
    return if handled_unavailable_namespaced_app_type

    app_type = available_app_type_for_namespace
    return unless app_type

    current_user.effective_app_type_id = app_type.id
    canonicalize_app_type_namespace(app_type)
  end

  private

  def no_redirect_after_change?
    params[:no_redirect].present?
  end

  def api_token_request?
    ApiTokenHeaderAuth.api_token_authentication_present?(request)
  end

  # Session, CSP, template, assets, administration, authentication, MFA and health
  # requests are deliberately unscoped; they do not represent an app-type page.
  # Most are outside AppTypeChange entirely. Shared admin help links and the Pages endpoints
  # and admin landing page also need to remain outside app type enforcement.
  def namespace_exempt_request?
    return true if controller_name == 'help' && current_admin &&
                   (params[:library].blank? || params[:library] == 'admin_reference')

    if controller_name == 'pages' && action_name == 'template'
      return true if request.env['restructure.app_type_ref'].blank?

      app_type = available_app_type_for_namespace
      unless app_type
        handle_unavailable_app_type
        return true
      end

      current_user.effective_app_type_id = app_type.id
      return canonicalize_app_type_namespace(app_type) || true
    end

    return true if controller_name == 'pages' && action_name == 'show' && params[:id] == 'version'
    return true if current_admin && controller_name == 'pages' &&
                   action_name.in?(%w[index home app_home]) && params[:use_app_type].blank?

    false
  end

  def handled_ui_app_type_switch
    return if api_token_request? || !request.format.html? || params[:use_app_type].blank?

    app_type = available_app_types.find do |candidate|
      candidate.id.to_s == params[:use_app_type].to_s || candidate.name == params[:use_app_type].to_s
    end
    unless app_type
      handle_unavailable_app_type
      return true
    end

    current_user.persist_app_type!(app_type.id) unless current_user.read_attribute(:app_type_id) == app_type.id
    current_user.effective_app_type_id = app_type.id

    target_namespace = namespace_path_for(app_type, request_path_without_switch_params)
    current_namespace = request.script_name.to_s
    base_script_name = request.env['restructure.app_type_base_script_name'].to_s
    expected_namespace = "#{base_script_name}#{AppTypeNamespaceMiddleware.namespace_for(app_type)}"
    return if no_redirect_after_change? && current_namespace == expected_namespace

    redirect_to target_namespace
    true
  end

  def handled_missing_app_type_namespace
    return if request.env['restructure.app_type_ref'].present?

    if request.get?
      app_type = default_available_app_type
      return handled_user_has_no_app_types unless app_type

      redirect_to namespace_path_for(app_type, request_fullpath)
      return true
    end

    render_namespace_required
    true
  end

  def handled_unavailable_namespaced_app_type
    ref = request.env['restructure.app_type_ref']
    return if ref.blank?

    return if available_app_type_for_namespace

    handle_unavailable_app_type
    true
  end

  def handle_unavailable_app_type
    msg = 'This app is not available'
    if request.format.html?
      flash[:warning] = msg
      redirect_to '/'
    else
      render json: { message: msg }, status: :forbidden
    end
  end

  def render_namespace_required
    msg = 'app type namespace required'
    if request.format.json?
      render json: { message: msg }, status: :bad_request
    else
      render plain: msg, status: :bad_request
    end
  end

  def available_app_types
    @available_app_types ||= Admin::AppType.all_available_to(current_user)
  end

  def available_app_type_for_namespace
    ref = request.env['restructure.app_type_ref']
    return if ref.blank?

    available_app_types.find { |app_type| app_type.id.to_s == ref || app_type.name == ref }
  end

  def default_available_app_type
    stored_id = current_user.read_attribute(:app_type_id)
    available_app_types.find { |app_type| app_type.id == stored_id } || available_app_types.first
  end

  def canonicalize_app_type_namespace(app_type)
    ref = request.env['restructure.app_type_ref']
    return unless request.get? && request.format.html? && ref.to_s.match?(/\A\d+\z/)
    return if ref == app_type.name

    redirect_to namespace_path_for(app_type, request_fullpath)
    true
  end

  def request_path_without_switch_params
    query = request.query_parameters.except('use_app_type', 'no_redirect').to_query
    [request.env['PATH_INFO'].presence || '/', query.presence].compact.join('?')
  end

  def request_fullpath
    query = request.query_parameters.to_query
    [request.env['PATH_INFO'].presence || '/', query.presence].compact.join('?')
  end

  def namespace_path_for(app_type, path)
    path = "/#{path}" unless path.start_with?('/')
    "#{AppTypeNamespaceMiddleware.namespace_for(app_type)}#{path}"
  end

  def handled_user_has_no_app_types
    return unless available_app_types.empty?

    msg = 'You have not been granted access to any application types. ' \
          'Contact an administrator to continue use of the application.'

    current_user.effective_app_type_id = nil

    respond_to do |type|
      type.html do
        sign_out current_user
        flash[:warning] = msg
        redirect_to '/'
      end
      type.json do
        render json: { message: msg }, status: :unauthorized
      end
    end
    true
  end
end

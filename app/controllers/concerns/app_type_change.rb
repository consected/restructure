# frozen_string_literal: true

# Resolves each authenticated user's app type from the URL namespace before navigation
# or controller actions run. AppTypeNamespaceMiddleware supplies the decoded namespace
# and original URL in the Rack environment; this concern validates access, selects the
# effective app type, and redirects legacy unprefixed requests. `use_app_type` remains
# only an explicit browser switch; API requests must carry the app type in the URL.
module AppTypeChange
  extend ActiveSupport::Concern

  included do
    # Navigation reads app-type config and permissions, so build it after resolving the namespace.
    skip_before_action :setup_navs
    before_action :setup_current_app_type
    before_action :setup_navs
  end

  protected

  # Resolve the current user's effective app type before navigation and controller actions.
  # @return [Boolean, nil] true after a namespace canonicalization redirect; otherwise nil
  # @note Sets the effective user app type or delegates to a handler. The handler response
  #       (not its return value alone) halts the Rails callback chain.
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

  # Check whether an explicit app switch requested suppression of its redirect.
  # @return [Boolean] true when the request includes `no_redirect`
  # @note Does not modify request or user state.
  def no_redirect_after_change?
    params[:no_redirect].present?
  end

  # Determine whether the request contains token-authentication credentials.
  # @return [Boolean] true when API token authentication is being attempted
  # @note Does not modify request or user state.
  def api_token_request?
    ApiTokenHeaderAuth.api_token_authentication_present?(request)
  end

  # Identify endpoints that intentionally bypass namespace resolution.
  # @return [Boolean] true when app-type enforcement should be bypassed for this request
  # @note A namespaced template still resolves and applies its app type here. An unavailable
  #       namespaced template triggers a response; only an unprefixed admin template is exempt.
  def namespace_exempt_request?
    return true if controller_name == 'help' && current_admin &&
                   (params[:library].blank? || params[:library] == 'admin_reference')

    if controller_name == 'pages' && action_name == 'template'
      return true if current_admin && request.env['restructure.app_type_ref'].blank?
      return false if request.env['restructure.app_type_ref'].blank?

      app_type = available_app_type_for_namespace
      unless app_type
        handle_unavailable_app_type
        return true
      end

      current_user.effective_app_type_id = app_type.id
      return canonicalize_app_type_namespace(app_type) || true
    end

    # Keep the legacy /pages/version request exempt for existing callers; new code uses /app_version.
    return true if controller_name == 'pages' && action_name == 'show' && params[:id] == 'version'

    false
  end

  # Persist and apply a valid browser-requested app-type switch.
  # @return [Boolean, nil] true after a redirect/render, which halts the callback chain; nil when no switch is handled
  # @note Persists the user's selected preference, updates the effective request context, and may redirect.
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

  # Require an app namespace on requests that were not otherwise handled.
  # @return [Boolean, nil] true after redirecting or rendering a 400 response; nil when a namespace is present
  # @note The performed redirect/render halts the callback chain; no request state changes otherwise.
  def handled_missing_app_type_namespace
    return if request.env['restructure.app_type_ref'].present?

    if request.get? || request.head?
      app_type = default_available_app_type
      return handled_user_has_no_app_types unless app_type

      redirect_to namespace_path_for(app_type, request_fullpath)
      return true
    end

    render_namespace_required
    true
  end

  # Reject a namespaced app type the current user cannot access.
  # @return [Boolean, nil] true after handling an unavailable app response; nil when the namespace is available
  # @note The performed redirect/render halts the callback chain; no request state changes when available.
  def handled_unavailable_namespaced_app_type
    ref = request.env['restructure.app_type_ref']
    return if ref.blank?

    return if available_app_type_for_namespace

    handle_unavailable_app_type
    true
  end

  # Respond to an app-type namespace that is unavailable to the current user.
  # @return [void]
  # @note Sets an HTML warning and redirects home, or returns a forbidden JSON response.
  def handle_unavailable_app_type
    msg = 'This app is not available'
    if request.format.html?
      flash[:warning] = msg
      redirect_to '/'
    else
      render json: { message: msg }, status: :forbidden
    end
  end

  # Return a 400 response when a request method cannot be redirected to a namespace.
  # @return [void]
  # @note Renders JSON for JSON requests and plain text otherwise.
  def render_namespace_required
    msg = 'app type namespace required'
    if request.format.json?
      render json: { message: msg }, status: :bad_request
    else
      render plain: msg, status: :bad_request
    end
  end

  # Return and memoize the app types the current user may access.
  # @return [Array<Admin::AppType>] app types available to the current user
  # @note Memoizes the result for this controller instance.
  def available_app_types
    @available_app_types ||= Admin::AppType.all_available_to(current_user)
  end

  # Find an available app type matching the decoded namespace reference.
  # @return [Admin::AppType, nil] the matching available app type, if any
  # @note Does not modify request or user state.
  def available_app_type_for_namespace
    ref = request.env['restructure.app_type_ref']
    return if ref.blank?

    available_app_types.find { |app_type| app_type.id.to_s == ref || app_type.name == ref }
  end

  # Choose the user's stored app type when available, otherwise the first available app.
  # @return [Admin::AppType, nil] the chosen default app type
  # @note Does not modify request or user state.
  def default_available_app_type
    stored_id = current_user.read_attribute(:app_type_id)
    available_app_types.find { |app_type| app_type.id == stored_id } || available_app_types.first
  end

  # Redirect numeric HTML namespaces to the canonical app-type name.
  # @param app_type [Admin::AppType] the app type resolved from the namespace
  # @return [Boolean, nil] true after redirecting; nil when no canonicalization is needed
  # @note Redirects only HTML GET requests, leaving writes and API paths unchanged.
  def canonicalize_app_type_namespace(app_type)
    ref = request.env['restructure.app_type_ref']
    return unless request.get? && request.format.html? && ref.to_s.match?(/\A\d+\z/)
    return if ref == app_type.name

    redirect_to namespace_path_for(app_type, request_fullpath)
    true
  end

  # Rebuild the request path while dropping explicit switch-only query parameters.
  # @return [String] the current path and remaining query string
  # @note Does not modify the request.
  def request_path_without_switch_params
    query = request.query_parameters.except('use_app_type', 'no_redirect').to_query
    [request.env['PATH_INFO'].presence || '/', query.presence].compact.join('?')
  end

  # Rebuild the original path and full query string for a namespace redirect.
  # @return [String] the current path and original query string
  # @note Does not modify the request.
  def request_fullpath
    query = request.query_parameters.to_query
    [request.env['PATH_INFO'].presence || '/', query.presence].compact.join('?')
  end

  # Prefix an app-relative path with a specific app type's URL namespace.
  # @param app_type [Admin::AppType] the app type for the target namespace
  # @param path [String] the app-relative path and optional query string
  # @return [String] the namespaced URL
  # @note Does not modify the request or app type.
  def namespace_path_for(app_type, path)
    path = "/#{path}" unless path.start_with?('/')
    "#{AppTypeNamespaceMiddleware.namespace_for(app_type)}#{path}"
  end

  # Sign out a user who has no available app types and respond with an explanatory error.
  # @return [Boolean, nil] true after redirecting or rendering an error, which halts the callback chain
  # @note HTML requests sign the user out and redirect; JSON requests receive an unauthorized response.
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

# frozen_string_literal: true

# Test adapters model the namespace that Rack middleware supplies in production.
module AppTypeNamespaceSpecSupport
  def namespaced_path(app_type_or_user, path)
    app_type = app_type_for_namespace(app_type_or_user)
    return path unless app_type

    path = "/#{path}" unless path.start_with?('/')
    "/app_types/#{ERB::Util.url_encode(app_type.name).tr('+', '%20')}#{path}"
  end

  def without_app_type_namespace!
    @app_type_namespace_opt_out = true
    RSpec.current_example.metadata[:app_type_namespace] = false
  end

  private

  def app_type_namespace_opted_out?
    @app_type_namespace_opt_out ||
      RSpec.current_example&.metadata&.dig(:app_type_namespace) == false
  end

  def app_type_for_namespace(app_type_or_user)
    case app_type_or_user
    when Admin::AppType
      app_type_or_user
    when User
      Admin::AppType.find_by(id: app_type_or_user.read_attribute(:app_type_id))
    when Integer
      Admin::AppType.find_by(id: app_type_or_user)
    when String
      if app_type_or_user.match?(/\A\d+\z/)
        Admin::AppType.find_by(id: app_type_or_user.to_i)
      else
        Admin::AppType.find_by(name: app_type_or_user)
      end
    end
  end

  def app_type_namespace_user(request_options = {})
    return @app_type_namespace_signed_in_user if @app_type_namespace_signed_in_user.is_a?(User)

    signed_in_user = controller.current_user if respond_to?(:controller) && controller&.respond_to?(:current_user)
    return signed_in_user if signed_in_user.is_a?(User)

    test_users = instance_variables.filter_map do |name|
      user = instance_variable_get(name)
      user if user.is_a?(User) && user.persisted?
    end
    return test_users.last if test_users.any?

    params = request_options[:params] || {}
    headers = request_options[:headers] || {}
    query = request_options[:path].to_s.split('?', 2).last
    query_params = Rack::Utils.parse_nested_query(query.to_s)
    email = params[:user_email] || params['user_email'] ||
            headers['X-User-Email'] || headers['HTTP_X_USER_EMAIL'] ||
            query_params['user_email']
    User.active.find_by(email: email.to_s.downcase) if email.present?
  rescue StandardError
    nil
  end

  def apply_controller_app_type_namespace(user = nil)
    return if app_type_namespace_opted_out?

    env = request.env
    return if env['restructure.app_type_namespace_opt_out'] || env['restructure.app_type_ref'].present?

    controller_path = @controller&.controller_path.to_s
    return if %w[admin admins users mfa].include?(controller_path)

    user ||= @controller&.current_user
    return unless user.is_a?(User)

    app_type = app_type_for_namespace(user)
    return unless app_type

    base_script_name = env['SCRIPT_NAME'].to_s
    return if base_script_name.start_with?('/app_types/')

    namespace = "/app_types/#{ERB::Util.url_encode(app_type.name).tr('+', '%20')}"
    path_info = env['PATH_INFO'].presence || '/'
    env['SCRIPT_NAME'] = "#{base_script_name}#{namespace}"
    env['restructure.app_type_ref'] = app_type.name
    env['restructure.app_type_base_script_name'] = base_script_name
    env['restructure.app_type_original_path'] = "#{namespace}#{path_info}"
    env['restructure.app_type_original_query'] = env['QUERY_STRING'].to_s
    env['restructure.app_type_script_name'] = env['SCRIPT_NAME']
  end

  def namespaced_request_path(path, request_options = {})
    return path unless path.is_a?(String) && path.start_with?('/')
    return path if app_type_namespace_opted_out? || path.start_with?('/app_types/')

    route_path = path.split('?', 2).first
    return path if unscoped_namespace_path?(route_path)
    if @app_type_namespace_signed_in_admin &&
       route_path.in?(%w[/pages /pages/ /pages/home /pages/app_home])
      return path
    end
    return path if @app_type_namespace_signed_in_admin && route_path.start_with?('/help')

    app_type = app_type_namespace_user(request_options)&.then { |user| app_type_for_namespace(user) }
    return path unless app_type

    query = path.split('?', 2).last
    namespaced = namespaced_path(app_type, route_path)
    query.present? ? "#{namespaced}?#{query}" : namespaced
  end

  def unscoped_namespace_path?(path)
    AppTypeNamespaceMiddleware::UNSCOPED_ROUTE_PREFIXES.any? do |prefix|
      path == prefix || path.start_with?("#{prefix}/")
    end || path == '/pages/version'
  end
end

module NamespacedControllerSpecRequests
  include AppTypeNamespaceSpecSupport

  def process(action, *args, **kwargs, &block)
    apply_controller_app_type_namespace
    super
  end
end

module NamespacedControllerSignIn
  include AppTypeNamespaceSpecSupport

  def sign_in(resource, *args, **kwargs, &block)
    result = super
    apply_controller_app_type_namespace(resource) if resource.is_a?(User)
    result
  end
end

module NamespacedIntegrationSpecRequests
  include AppTypeNamespaceSpecSupport

  def get(path, **options)
    super(namespaced_request_path(path, options), **options)
  end

  def post(path, **options)
    super(namespaced_request_path(path, options), **options)
  end

  def put(path, **options)
    super(namespaced_request_path(path, options), **options)
  end

  def patch(path, **options)
    super(namespaced_request_path(path, options), **options)
  end

  def delete(path, **options)
    super(namespaced_request_path(path, options), **options)
  end

  def head(path, **options)
    super(namespaced_request_path(path, options), **options)
  end
end

module TrackNamespacedSignIn
  def sign_in(resource, *args, **kwargs, &block)
    @app_type_namespace_signed_in_user = resource if resource.is_a?(User)
    @app_type_namespace_signed_in_admin = resource if resource.is_a?(Admin)
    super
  end

  def sign_out(resource = nil, *args, **kwargs, &block)
    if resource.nil? || resource == :user || resource.equal?(@app_type_namespace_signed_in_user)
      @app_type_namespace_signed_in_user = nil
    end
    @app_type_namespace_signed_in_admin = nil if resource.nil? || resource == :admin ||
                                                   resource.equal?(@app_type_namespace_signed_in_admin)
    super
  end
end

module TrackNamespacedWardenLogin
  def login_as(resource, *args, **kwargs, &block)
    @app_type_namespace_signed_in_user = resource if resource.is_a?(User)
    @app_type_namespace_signed_in_admin = resource if resource.is_a?(Admin)
    super
  end

  def logout(scope = :user, *args, **kwargs, &block)
    @app_type_namespace_signed_in_user = nil if scope == :user
    @app_type_namespace_signed_in_admin = nil if scope == :admin
    super
  end
end

ActionController::TestCase::Behavior.prepend(NamespacedControllerSpecRequests)
Devise::Test::ControllerHelpers.prepend(NamespacedControllerSignIn)
ActionDispatch::Integration::Runner.prepend(NamespacedIntegrationSpecRequests)
Devise::Test::IntegrationHelpers.prepend(TrackNamespacedSignIn)
Warden::Test::Helpers.prepend(TrackNamespacedWardenLogin)

# frozen_string_literal: true

# Exposes /app_types/:app_type/... as Rack's mount point so Rails route helpers
# automatically preserve the app namespace without changing the route table.
class AppTypeNamespaceMiddleware
  APP_TYPE_PREFIX = %r{\A/app_types/([^/]+)(?=/|\z)}

  # These endpoints are deliberately unscoped: they serve framework/authentication
  # plumbing or shared resources rather than an app-type-specific user page.
  UNSCOPED_ROUTE_PREFIXES = %w[
    /admin /admins /users /mfa /assets /packs /client_logs
    /csp-violation-report-endpoint /health /healthz /ready /live /up
    /favicon.ico /robots.txt /child_error_reporter
  ].freeze

  def initialize(app)
    @app = app
  end

  def call(env)
    path_info = env['PATH_INFO'].to_s
    match = APP_TYPE_PREFIX.match(path_info)
    return @app.call(env) unless match

    env['restructure.app_type_original_path'] = path_info
    env['restructure.app_type_original_query'] = env['QUERY_STRING'].to_s
    app_type_ref = Rack::Utils.unescape_path(match[1])
    remainder = path_info[match[0].length..]
    remainder = '/' if remainder.blank?

    if unscoped_route?(remainder)
      env['PATH_INFO'] = remainder
      return @app.call(env)
    end

    base_script_name = env['SCRIPT_NAME'].to_s
    env['restructure.app_type_base_script_name'] = base_script_name
    env['SCRIPT_NAME'] = "#{base_script_name}#{match[0]}"
    env['PATH_INFO'] = remainder
    env['restructure.app_type_ref'] = app_type_ref
    env['restructure.app_type_script_name'] = env['SCRIPT_NAME']
    @app.call(env)
  end

  private

  def unscoped_route?(path)
    UNSCOPED_ROUTE_PREFIXES.any? { |prefix| path == prefix || path.start_with?("#{prefix}/") } ||
      # This shared application-version endpoint refreshes a session and is app-independent.
      path == '/pages/version'
  end
end

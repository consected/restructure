# frozen_string_literal: true

# Exposes /app_types/:app_type/... as Rack's mount point so Rails route helpers
# automatically preserve the app namespace without changing the route table.
#
# The middleware sets the following request environment keys:
# - `restructure.app_type_ref`: decoded app-type name or ID from the URL; consumed by
#   `AppTypeChange` to resolve and authorize the request, and by `ApiAwareFailureApp`
#   to restore the request's authentication location.
# - `restructure.app_type_base_script_name`: deployment mount point before the app
#   namespace; consumed by `ApplicationController` and `ApplicationHelper` for
#   un-namespaced authentication URLs, by `PagesController` for admin home URLs,
#   by `AppTypeChange` when rebuilding switch URLs, and by `ApiAwareFailureApp`.
# - `restructure.app_type_original_path`: full original namespaced path; consumed by
#   `ApplicationController#store_namespaced_auth_location` and
#   `ApiAwareFailureApp#attempted_path`.
# - `restructure.app_type_original_query`: original query string; consumed by the
#   same authentication return-location methods as `original_path`.
class AppTypeNamespaceMiddleware
  APP_TYPE_PREFIX = %r{\A/app_types/([^/]+)(?=/|\z)}

  # These endpoints are deliberately unscoped: they serve framework/authentication
  # plumbing or shared resources rather than an app-type-specific user page.
  UNSCOPED_ROUTE_PREFIXES = %w[
    /admin /admins /users /mfa /assets /client_logs
    /csp-violation-report-endpoint /child_error_reporter
    /favicon.png /icon.png /icon.svg /restructure-logo.svg /robots.txt
    /sounds /fonts /app_specific
  ].freeze

  # Static template bundles and both the dedicated and legacy version endpoints are app-independent.
  UNSCOPED_PATH_PATTERNS = [
    %r{\A/handlebars-[^/]+(/|\z)},
    %r{\A/app_version(\.\w+)?\z},
    %r{\A/pages/version(\.\w+)?\z}
  ].freeze

  # @param path [String] a path without any app type namespace
  # @return [Boolean] true if the path is deliberately not app type specific
  def self.unscoped_path?(path)
    path = path.to_s.split(/[?#]/, 2).first.to_s
    UNSCOPED_ROUTE_PREFIXES.any? { |prefix| path == prefix || path.start_with?("#{prefix}/") } ||
      UNSCOPED_PATH_PATTERNS.any? { |pattern| pattern.match?(path) }
  end

  # @return [Hash] browser configuration for app-independent paths
  def self.unscoped_client_config
    {
      'prefixes' => UNSCOPED_ROUTE_PREFIXES,
      'patterns' => UNSCOPED_PATH_PATTERNS.map { |pattern| javascript_regex_source(pattern) }
    }
  end

  # Convert anchored Ruby regular expressions to strict JavaScript RegExp sources.
  # @param pattern [Regexp]
  # @return [String]
  def self.javascript_regex_source(pattern)
    pattern.source.gsub('\\A') { '^' }.gsub('\\z') { '$(?![\\s\\S])' }
  end

  # Build an app-type namespace using a percent-encoded single path segment.
  # @param app_type_or_name [Admin::AppType, String]
  # @return [String]
  def self.namespace_for(app_type_or_name)
    name = app_type_or_name.respond_to?(:name) ? app_type_or_name.name : app_type_or_name
    "/app_types/#{ERB::Util.url_encode(name.to_s).tr('+', '%20')}"
  end

  def initialize(app)
    @app = app
  end

  # Resolve app-type namespaces and rewrite Rack's path fields before downstream middleware.
  # @param env [Hash] the Rack request environment
  # @return [Array] the downstream Rack response, or a 404 for a namespaced unscoped path
  # @note Steps: pass unprefixed paths through; decode the app-type reference; reject namespaced
  #       shared/authentication paths; preserve the original URL and mount point in the request
  #       environment; then move the namespace into SCRIPT_NAME and leave the remainder in
  #       PATH_INFO. Rewriting must happen at Rack level so host authorization, static files,
  #       sessions, Warden, Devise, and routing all observe the same namespace. Unscoped paths
  #       return 404 here because they must not reach static serving or be interpreted as
  #       app-scoped routes.
  def call(env)
    path_info = env['PATH_INFO'].to_s
    match = APP_TYPE_PREFIX.match(path_info)
    return @app.call(env) unless match

    app_type_ref = Rack::Utils.unescape_path(match[1])
    namespace = self.class.namespace_for(app_type_ref)
    remainder = path_info[match[0].length..]
    remainder = '/' if remainder.blank?

    if self.class.unscoped_path?(remainder)
      return [404, { 'Content-Type' => 'text/plain', 'Content-Length' => '9' }, ['Not Found']]
    end

    env['restructure.app_type_original_query'] = env['QUERY_STRING'].to_s
    base_script_name = env['SCRIPT_NAME'].to_s
    env['restructure.app_type_original_path'] = "#{namespace}#{remainder}"
    env['restructure.app_type_base_script_name'] = base_script_name
    env['SCRIPT_NAME'] = "#{base_script_name}#{namespace}"
    env['PATH_INFO'] = remainder
    env['restructure.app_type_ref'] = app_type_ref
    @app.call(env)
  end
end

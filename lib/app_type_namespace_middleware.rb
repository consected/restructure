# frozen_string_literal: true

# Exposes /app_types/:app_type/... as Rack's mount point so Rails route helpers
# automatically preserve the app namespace without changing the route table.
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

  # Static template bundles and the shared version endpoint are app-independent.
  UNSCOPED_PATH_PATTERNS = [
    %r{\A/handlebars-[^/]+(/|\z)},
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

  def call(env)
    path_info = env['PATH_INFO'].to_s
    match = APP_TYPE_PREFIX.match(path_info)
    return @app.call(env) unless match

    env['restructure.app_type_original_query'] = env['QUERY_STRING'].to_s
    app_type_ref = Rack::Utils.unescape_path(match[1])
    namespace = self.class.namespace_for(app_type_ref)
    remainder = path_info[match[0].length..]
    remainder = '/' if remainder.blank?

    if self.class.unscoped_path?(remainder)
      env['restructure.app_type_original_path'] = path_info
      env['PATH_INFO'] = remainder
      return @app.call(env)
    end

    base_script_name = env['SCRIPT_NAME'].to_s
    env['restructure.app_type_original_path'] = "#{namespace}#{remainder}"
    env['restructure.app_type_base_script_name'] = base_script_name
    env['SCRIPT_NAME'] = "#{base_script_name}#{namespace}"
    env['PATH_INFO'] = remainder
    env['restructure.app_type_ref'] = app_type_ref
    env['restructure.app_type_script_name'] = env['SCRIPT_NAME']
    @app.call(env)
  end
end

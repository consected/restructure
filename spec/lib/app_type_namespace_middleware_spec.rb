# frozen_string_literal: true

# These unit specs verify that app-type URL prefixes become Rack SCRIPT_NAME values
# without changing the route path, while namespaced requests to unscoped paths fail closed.
require 'rails_helper'

RSpec.describe AppTypeNamespaceMiddleware do
  let(:app) do
    lambda do |env|
      [200, {}, [env['PATH_INFO']]]
    end
  end

  it 'moves an app type prefix from PATH_INFO into SCRIPT_NAME and exposes the reference' do
    env = Rack::MockRequest.env_for('/app_types/study-info/masters/12?filter=recent')
    response = described_class.new(app).call(env)

    expect(env['SCRIPT_NAME']).to eq('/app_types/study-info')
    expect(env['PATH_INFO']).to eq('/masters/12')
    expect(env['restructure.app_type_ref']).to eq('study-info')
    expect(env['restructure.app_type_original_path']).to eq('/app_types/study-info/masters/12')
    expect(env['restructure.app_type_original_query']).to eq('filter=recent')
    expect(response.last).to eq(['/masters/12'])
  end

  it 'encodes app type names as path segments and decodes encoded namespace refs' do
    expect(described_class.namespace_for('test esign')).to eq('/app_types/test%20esign')
    expect(described_class.namespace_for('test+esign')).to eq('/app_types/test%2Besign')

    env = Rack::MockRequest.env_for('/app_types/test%20esign/masters')
    described_class.new(app).call(env)

    expect(env['SCRIPT_NAME']).to eq('/app_types/test%20esign')
    expect(env['restructure.app_type_ref']).to eq('test esign')

    env = Rack::MockRequest.env_for('/app_types/test+esign/masters')
    described_class.new(app).call(env)

    expect(env['SCRIPT_NAME']).to eq('/app_types/test%2Besign')
    expect(env['restructure.app_type_ref']).to eq('test+esign')
  end

  it 'appends the namespace to an existing mount point' do
    env = Rack::MockRequest.env_for('/app_types/study-info/masters')
    env['SCRIPT_NAME'] = '/mounted'

    described_class.new(app).call(env)

    expect(env['SCRIPT_NAME']).to eq('/mounted/app_types/study-info')
    expect(env['PATH_INFO']).to eq('/masters')
  end

  it 'rejects namespaced requests to every unscoped route and pattern without calling the app' do
    unscoped_paths = described_class::UNSCOPED_ROUTE_PREFIXES.map do |prefix|
      "#{prefix}/namespace-rejection-check"
    end
    unscoped_paths.push(
      '/admin/home',
      '/handlebars-test/gen-abc123/templates/x.js',
      '/app_version',
      '/app_version.json',
      '/pages/version',
      '/pages/version.json'
    )

    expect(app).not_to receive(:call)

    unscoped_paths.each do |unscoped_path|
      original_path = "/app_types/study/#{unscoped_path.delete_prefix('/')}"
      env = Rack::MockRequest.env_for(original_path)
      env['restructure.app_type_original_path'] = 'preserve-this-path'
      env['restructure.app_type_original_query'] = 'preserve-this-query'
      response = described_class.new(app).call(env)

      expect(response.first).to eq(404), original_path
      expect(response[1]['Content-Type']).to eq('text/plain')
      expect(response.last.join).to eq('Not Found'), original_path
      expect(env['PATH_INFO']).to eq(original_path)
      expect(env['SCRIPT_NAME']).to eq('')
      expect(env['restructure.app_type_original_path']).to eq('preserve-this-path')
      expect(env['restructure.app_type_original_query']).to eq('preserve-this-query')
      expect(env['restructure.app_type_ref']).to be_nil
    end
  end

  it 'passes unprefixed unscoped paths through unchanged' do
    unscoped_paths = described_class::UNSCOPED_ROUTE_PREFIXES.map do |prefix|
      "#{prefix}/namespace-rejection-check"
    end
    unscoped_paths.push(
      '/admin/home',
      '/handlebars-test/gen-abc123/templates/x.js',
      '/app_version',
      '/app_version.json',
      '/pages/version',
      '/pages/version.json'
    )

    unscoped_paths.each do |path|
      env = Rack::MockRequest.env_for(path)
      response = described_class.new(app).call(env)

      expect(response.first).to eq(200), path
      expect(response.last).to eq([path])
      expect(env['PATH_INFO']).to eq(path)
      expect(env['SCRIPT_NAME']).to eq('')
      expect(env['restructure.app_type_ref']).to be_nil
    end
  end

  it 'keeps unlisted paths scoped' do
    ['/app_types/study/health', '/app_types/study/packs/a.js',
     '/app_types/study/favicon.ico'].each do |path|
      env = Rack::MockRequest.env_for(path)

      described_class.new(app).call(env)

      expect(env['SCRIPT_NAME']).to eq('/app_types/study')
      expect(env['PATH_INFO']).to eq(path.delete_prefix('/app_types/study'))
      expect(env['restructure.app_type_ref']).to eq('study')
    end
  end

  it 'exposes the unscoped paths as a client configuration with JavaScript-safe regex sources' do
    expect(described_class.unscoped_client_config).to eq(
      'prefixes' => described_class::UNSCOPED_ROUTE_PREFIXES,
      'patterns' => [
        '^/handlebars-[^/]+(/|$(?![\\s\\S]))',
        '^/app_version(\\.\\w+)?$(?![\\s\\S])',
        '^/pages/version(\\.\\w+)?$(?![\\s\\S])'
      ]
    )
    expect(described_class.javascript_regex_source(%r{\A/example\z}))
      .to eq('^/example$(?![\\s\\S])')
  end

  it 'only includes real routes or public resources in the unscoped prefix list' do
    described_class::UNSCOPED_ROUTE_PREFIXES.each do |prefix|
      public_path = Rails.public_path.join(prefix.delete_prefix('/'))
      route_paths = Rails.application.routes.routes.filter_map do |route|
        route_path = route.path.spec.to_s.split('(', 2).first
        next unless route_path == prefix || route_path.start_with?("#{prefix}/")

        route_path.gsub(%r{:[^/]+}, '1').gsub(%r{\*[^/]+}, 'x')
      end
      candidate_paths = ([prefix, "#{prefix}/x"] + route_paths).uniq
      has_route = candidate_paths.any? do |path|
        %i[get post].any? do |method|
          route = Rails.application.routes.recognize_path(path, method:)
          route[:controller] != 'bad_route' || route[:action] != 'not_routed'
        rescue ActionController::RoutingError
          false
        end
      end

      expect(has_route || File.exist?(public_path) || File.symlink?(public_path))
        .to be(true), "Expected #{prefix.inspect} to correspond to a real route or public resource"
    end
  end

  it 'only includes patterns that match real routes or public resources' do
    route_paths = Rails.application.routes.routes.flat_map do |route|
      route_path = route.path.spec.to_s.split('(', 2).first
      route_path = route_path.gsub(%r{:[^/]+}, 'version').gsub(%r{\*[^/]+}, 'x')
      [route_path, "#{route_path}.json"]
    end.uniq
    public_paths = Rails.public_path.children.map { |path| "/#{path.basename}" }

    described_class::UNSCOPED_PATH_PATTERNS.each do |pattern|
      matching_paths = (route_paths + public_paths).grep(pattern)
      has_route = matching_paths.any? do |path|
        %i[get post].any? do |method|
          route = Rails.application.routes.recognize_path(path, method:)
          route[:controller] != 'bad_route' || route[:action] != 'not_routed'
        rescue ActionController::RoutingError
          false
        end
      end
      has_public_resource = public_paths.any? do |path|
        resource_path = Rails.public_path.join(path.delete_prefix('/'))
        pattern.match?(path) && (resource_path.exist? || resource_path.symlink?)
      end

      expect(has_route || has_public_resource).to be(true),
                                                  "Expected #{pattern.inspect} to match a real route or public resource"
    end
  end

  it 'preserves the namespace for app-specific template requests' do
    env = Rack::MockRequest.env_for('/app_types/study/pages/1/template')

    described_class.new(app).call(env)

    expect(env['SCRIPT_NAME']).to eq('/app_types/study')
    expect(env['PATH_INFO']).to eq('/pages/1/template')
    expect(env['restructure.app_type_ref']).to eq('study')
  end

  it 'leaves unprefixed paths unchanged' do
    env = Rack::MockRequest.env_for('/masters/12')

    described_class.new(app).call(env)

    expect(env['SCRIPT_NAME']).to eq('')
    expect(env['PATH_INFO']).to eq('/masters/12')
    expect(env['restructure.app_type_ref']).to be_nil
  end
end

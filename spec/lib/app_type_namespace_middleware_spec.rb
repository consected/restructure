# frozen_string_literal: true

# These unit specs verify that app-type URL prefixes become Rack SCRIPT_NAME values
# without changing the route path, while explicitly unscoped routes remain unscoped.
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

  it 'leaves admin, authentication, asset and health-check paths unscoped' do
    ['/app_types/study/admin/users', '/app_types/study/users/sign_in',
     '/app_types/study/mfa/step1.json', '/app_types/study/client_logs',
     '/app_types/study/csp-violation-report-endpoint', '/app_types/study/assets/application.js',
     '/app_types/study/healthz', '/app_types/study/pages/version',
     '/app_types/study/handlebars-test/gen-abc123/templates/x.js', '/app_types/study/sounds/session-warning-beep.wav'].each do |path|
      env = Rack::MockRequest.env_for(path)

      described_class.new(app).call(env)

      expect(env['SCRIPT_NAME']).to eq('')
      expect(env['PATH_INFO']).to eq(path.delete_prefix('/app_types/study'))
      expect(env['restructure.app_type_ref']).to be_nil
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

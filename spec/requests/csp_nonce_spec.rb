# frozen_string_literal: true

# These request specs verify CSP nonces for anonymous and signed-in visitors and CSP report handling.
require 'rails_helper'

describe 'CSP nonce and violation reporting', type: :request do
  include UserSupport

  def policy_header
    response.headers['Content-Security-Policy-Report-Only']
  end

  def nonce
    match = policy_header&.match(/'nonce-([^']*)'/)
    match&.[](1)
  end
  let(:session_cookie_name) { Rails.application.config.session_options[:key] }

  it 'sets a non-empty policy nonce on anonymous sign-in pages and inline scripts' do
    get '/users/sign_in'

    expect(response).to have_http_status(:ok)
    expect(policy_header).to be_present
    expect(policy_header).not_to include("'nonce-'")
    expect(nonce).to be_present

    inline_scripts = response.parsed_body.css('script').reject { |script| script['src'].present? }
    expect(inline_scripts).not_to be_empty
    inline_scripts.each do |script|
      expect(script['nonce']).to be_present
      expect(script['nonce']).to eq(nonce)
    end
  end

  it 'generates distinct anonymous nonces without setting a session cookie or creating a session row' do
    sessions_before = ActiveRecord::SessionStore::Session.count

    # /pages/version.json redirects anonymous visitors to sign-in, but the CSP header is still set on the redirect
    get '/pages/version.json'
    first_nonce = nonce
    first_set_cookie = response.headers['Set-Cookie']

    get '/pages/version.json'
    second_nonce = nonce
    second_set_cookie = response.headers['Set-Cookie']

    expect(first_nonce).to be_present
    expect(second_nonce).to be_present
    expect(second_nonce).not_to eq(first_nonce)
    [first_set_cookie, second_set_cookie].each do |set_cookie|
      expect(set_cookie.to_s).not_to include("#{session_cookie_name}=")
    end
    expect(ActiveRecord::SessionStore::Session.count).to eq(sessions_before)
  end

  it 'does not expose the session id in signed-in request nonces' do
    user, = create_user
    sign_in user

    get '/users/sign_in'

    expect(response).to have_http_status(:found)
    session_id = response.request.session.id.to_s
    expect(session_id).to be_present
    expect(nonce).to be_present
    expect(nonce).not_to eq(session_id)
    expect(nonce).not_to include(session_id)
  end

  it 'uses a per-request nonce for anonymous visitors with a stale session cookie' do
    cookies[session_cookie_name] = 'stale-session-id'

    get '/users/sign_in'
    first_nonce = nonce
    get '/users/sign_in'
    second_nonce = nonce

    expect(first_nonce).to be_present
    expect(first_nonce).not_to eq('stale-session-id')
    expect(second_nonce).not_to eq(first_nonce)
  end

  it 'matches signed-in inline script nonces to the CSP header of the same response' do
    user, = create_user
    sign_in user

    get '/pages/1/template'
    header_nonce = nonce
    inline_scripts = response.parsed_body.css('script').reject { |script| script['src'].present? }

    expect(response).to have_http_status(:ok)
    expect(header_nonce).to be_present
    expect(inline_scripts).not_to be_empty
    inline_scripts.each do |script|
      expect(script['nonce']).to eq(header_nonce)
    end
  end

  it 'keeps signed-in nonces stable across requests once the session is authenticated' do
    user, = create_user
    sign_in user

    # The first authenticated request renews the session id, so warm up before comparing nonces
    get '/pages/1/template'
    expect(response).to have_http_status(:ok)

    get '/pages/1/template'
    first_nonce = nonce
    expect(first_nonce).to be_present

    get '/pages/1/template'
    expect(response).to have_http_status(:ok)
    expect(nonce).to eq(first_nonce)
  end

  it 'derives signed-in nonces from a keyed HMAC of the session id' do
    user, = create_user
    sign_in user

    get '/users/sign_in'

    session_id = response.request.session.id.to_s
    expected_nonce = Base64.strict_encode64(
      OpenSSL::HMAC.digest('SHA256', Rails.application.key_generator.generate_key('csp-nonce'), "csp-nonce:#{session_id}")[0, 16]
    )

    expect(nonce).to eq(expected_nonce)
  end

  it 'accepts an empty CSP report body' do
    post '/csp-violation-report-endpoint', params: '', headers: { 'CONTENT_TYPE' => 'application/csp-report' }

    expect(response.status).to eq(204)
  end

  it 'logs CSP reports on one line and without URL query strings' do
    body = "{\"csp-report\":{\"document-uri\":\"http://localhost/users/password/edit?reset_password_token=secret123\"}}\nforged line"

    expect(Rails.logger).to receive(:warn).with(
      'CSP Violation: {"csp-report":{"document-uri":"http://localhost/users/password/edit"}} forged line'
    )

    post '/csp-violation-report-endpoint', params: body, headers: { 'CONTENT_TYPE' => 'application/csp-report' }

    expect(response.status).to eq(204)
  end

  it 'accepts anonymous CSP reports without redirecting and logs a truncated warning' do
    long_value = 'x' * 2_500
    report = { 'csp-report' => { 'violated-directive' => 'script-src', 'detail' => long_value } }

    expect(Rails.logger).to receive(:warn) do |message|
      expect(message).to start_with('CSP Violation: ')
      expect(message.length).to eq('CSP Violation: '.length + 2_000)
    end

    post '/csp-violation-report-endpoint', params: report, as: :json

    expect(response.status).to eq(204)
    expect(response.headers['Location']).to be_nil
  end

  it 'accepts CSP reports from signed-in users with temporary passwords' do
    user, = create_user
    user.update!(reset_password_sent_at: Time.current)
    expect(user.has_temp_password?).to be(true)
    sign_in user

    expect(Rails.logger).to receive(:warn).with(/CSP Violation/)

    post '/csp-violation-report-endpoint',
         params: { 'csp-report' => { 'violated-directive' => 'script-src' } }, as: :json

    expect(response.status).to eq(204)
    expect(response.headers['Location']).to be_nil
  end
end

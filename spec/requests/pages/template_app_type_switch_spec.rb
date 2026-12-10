# frozen_string_literal: true

# Request spec for the concrete app-type-switch race described in issue #1287.
#
# This is the end-to-end regression that the controller spec cannot provide:
# it captures the real token V_A that was embedded in the HTML of an actual
# page response, then switches the persisted user to app type B WITHOUT
# rendering a new page, and finally fetches /pages/V_A/template — exactly the
# sequence that caused browser cache-poisoning before the fix.
#
# Why this spec is necessary (and why the controller spec is not sufficient):
#   - spec/controllers/pages_controller_spec.rb proves the local conditional
#     branches (synthetic tokens, no real HTTP stack).
#   - spec/system/user/template_version_cache_poisoning_spec.rb proves the
#     browser-level headers via fetch(), including login-stable tokens.
#   - This spec reproduces the ORIGINAL bug sequence: the token encodes
#     app_type_A.id; after the DB row is switched to app_type_B the token is
#     stale because template_version now encodes B.  Without the fix the server
#     would still return B's content with normal cache headers under A's URL.
#
# Why a request spec (not a system spec) for this scenario:
#   Capybara's Selenium driver uses a separate Puma process whose DB connections
#   are independent of the test connection, causing a cross-process deadlock or
#   30 s script timeout when the server tries to render the template partial for
#   a newly-created, unconfigured app type.  In a request spec the controller
#   action and test setup share the same in-process connection, so no deadlock
#   occurs and the render completes quickly.
#
# Examples:
#   - Token V_A + user still on app-type A → private, one-hour browser caching
#   - Token V_A + user switched to app-type B → Cache-Control includes no-store
#   - The template_config salt is stable within a session and differs between sessions

require 'rails_helper'

RSpec.describe 'PagesController#template app-type-switch race (issue #1287)', type: :request do
  include ModelSupport
  include TemplateSessionSupport

  before(:each) do
    @admin, = create_admin
    @user, = create_user
    @app_type_a = @user.app_type

    sign_out :user
    @user.confirmed_at ||= Time.now
    @user.current_admin ||= @admin
    @user.save

    get '/users/sign_in'
    expect(response.status).to eq 200
    sign_in @user
  end

  # Extract the template_version token embedded by _setup_app.html.erb:
  #   _fpa.state.template_version = '<%= template_version %>';
  # This is the same token the browser reads and later uses as the URL token
  # in its deferred AJAX GET /pages/:id/template request.
  def embedded_template_version
    get '/masters/search'
    expect(response.status).to eq 200
    match = response.body.match(/_fpa\.state\.template_version\s*=\s*'([a-f0-9]{64})'/)
    expect(match).to be_present, 'expected _fpa.state.template_version to be embedded in the page HTML'
    match[1]
  end

  def embedded_template_config_salt(body)
    match = body.match(/_fpa\.state\.template_config_salt\s*=\s*["']([0-9a-f]{16})["']/)
    expect(match).to be_present, 'expected _fpa.state.template_config_salt to be embedded in the page HTML'
    match[1]
  end

  it 'embeds a stable salt for the current session and a different salt for another session' do
    get '/masters/search'
    expect(response).to have_http_status(:ok)
    first_salt = embedded_template_config_salt(response.body)

    get '/masters/search'
    expect(response).to have_http_status(:ok)
    expect(embedded_template_config_salt(response.body)).to eq(first_salt)

    second_session_salt = nil
    open_session do |other_session|
      sign_in @user
      other_session.get '/masters/search'
      expect(other_session.response).to have_http_status(:ok)
      second_session_salt = embedded_template_config_salt(other_session.response.body)
    end

    expect(second_session_salt).not_to eq(first_salt)
  end

  it 'embeds a salt on admin pages when only an admin is signed in' do
    get '/masters/search'
    expect(response).to have_http_status(:ok)

    sign_out :user
    sign_in @admin
    get '/admin/manage_users'

    expect(response).to have_http_status(:ok)
    expect(response.body).to include('_fpa.state.current_admin =')
    expect(response.body).not_to include('_fpa.state.current_user =')
    expect(embedded_template_config_salt(response.body)).to match(/\A[0-9a-f]{16}\z/)
  end

  describe 'positive path (no switch)' do
    it 'returns private one-hour Cache-Control without immutable for the current token' do
      token_a = embedded_template_version

      get template_request_url(token_a)

      expect(response).to have_http_status(:ok)
      expect(response.headers['Cache-Control']).to include('private')
      expect(response.headers['Cache-Control']).to include('max-age=3600')
      expect(response.headers['Cache-Control']).to include('must-revalidate')
      expect(response.headers['Cache-Control']).not_to include('immutable')
    end
  end

  describe 'race path (app-type switch without re-render)' do
    it 'returns no-store and omits immutable for token V_A after the user is switched to app-type B' do
      # Step 1: capture V_A — the token embedded in the page while the user is on A.
      # template_version = SHA256(partial_cache_key(:loaded)) includes app_type_a.id,
      # userrole, uac, item_updates, and server_cache_version.
      token_a = embedded_template_version
      token_a_session_key = template_session_key
      expect(token_a).to be_present

      # Step 2: simulate an app-type switch in another tab (or AppTypeChange).
      # The DB record is updated directly, but no new page is rendered — the
      # already-loaded page in tab-A still holds V_A.
      app_type_b = create_app_type(name: "cpt_b_#{SecureRandom.hex(4)}", label: 'CPT B')
      enable_user_app_access app_type_b, @user
      @user.reload.update_column(:app_type_id, app_type_b.id)

      # Step 3: the deferred fetch fires with V_A.  The server now reloads the
      # user (app_type_b.id), recomputes template_version → V_B ≠ V_A, and must
      # call prevent_cache instead of applying the normal one-hour cache headers.
      get template_request_url(token_a, session_key: token_a_session_key)

      expect(response).to have_http_status(:ok)
      cache_control = response.headers['Cache-Control']

      expect(cache_control).to include('no-store'),
        "Stale V_A token after app-type switch must get no-store — " \
        "without the fix the server would return app-type-B content as immutable " \
        "under the V_A URL, poisoning the browser cache for 7 days. " \
        "Got: #{cache_control}"

      expect(cache_control).not_to include('immutable'),
        "Stale V_A token must NOT be marked immutable after app-type switch. " \
        "Got: #{cache_control}"
    end
  end
end

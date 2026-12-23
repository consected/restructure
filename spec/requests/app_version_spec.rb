# frozen_string_literal: true

# These request specs verify the dedicated app-independent version endpoint,
# including its authentication, session-refresh, and legacy-route behavior.
require 'rails_helper'

RSpec.describe 'App version endpoint', type: :request do
  include UserSupport

  it 'redirects signed-out visitors to sign-in' do
    get '/app_version.json'

    expect(response).to redirect_to('/users/sign_in')
  end

  it 'returns the version to a signed-in user without requiring an app namespace' do
    user, = create_user
    sign_in user

    get '/app_version.json'

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body).to eq('version' => Application.version)
  end

  it 'returns the version to a signed-in admin' do
    admin, = create_admin
    sign_in admin, scope: :admin

    get '/app_version.json'

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body).to eq('version' => Application.version)
  end

  it 'refreshes both Devise scopes on a shared keep-alive request' do
    admin, = create_admin(with_matching_user: true)
    user = User.find_by!(email: admin.email)
    sign_in admin, scope: :admin
    sign_in user, scope: :user

    expect_any_instance_of(ApplicationController).to receive(:current_user).at_least(:once).and_call_original
    expect_any_instance_of(ApplicationController).to receive(:current_admin).at_least(:once).and_call_original

    get '/app_version.json', xhr: true

    expect(response).to have_http_status(:ok)
  end

  it 'keeps the legacy PagesController version endpoint working' do
    user, = create_user
    sign_in user

    get '/pages/version.json'

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body).to eq('version' => Application.version)
  end

  it 'rejects a namespaced request' do
    get '/app_types/example/app_version.json'

    expect(response).to have_http_status(:not_found)
  end
end

# frozen_string_literal: true

# These request specs verify namespaced app selection, fail-closed routing, per-app
# response caching, and the rule that only UI use_app_type switches persist a user choice.
require 'rails_helper'

RSpec.describe 'app type namespace', type: :request do
  include ModelSupport
  include MasterSupport

  around do |example|
    previous_setting = Settings::TwoFactorAuthDisabledForUser
    change_setting('TwoFactorAuthDisabledForUser', true)
    example.run
  ensure
    change_setting('TwoFactorAuthDisabledForUser', previous_setting)
  end

  before do
    @user, @good_password = create_user(nil, '', create_master: true)
    @user.update!(confirmed_at: Time.current)
    @stored_app_type = @user.app_type
    @other_app_type = create_app_type(name: "namespace-app-#{SecureRandom.hex(4)}",
                                      label: 'Namespace app')
    @unavailable_app_type = create_app_type(name: "unavailable-app-#{SecureRandom.hex(4)}",
                                            label: 'Unavailable app')
    enable_user_app_access(@other_app_type, @user)
    @master = create_master(@user)
    setup_access :player_contacts, access: :read, user: @user, app_type: @stored_app_type
    setup_access :player_contacts, access: :read, user: @user, app_type: @other_app_type
    @user_token = @user.authentication_token
  end

  def namespace_path(app_type, path)
    "/app_types/#{app_type.name}#{path}"
  end

  def api_credentials
    { user_email: @user.email, user_token: @user_token }
  end

  it 'isolates the effective app type across two namespaces in one user session' do
    sign_in @user

    get namespace_path(@stored_app_type, '/masters/search')
    expect(response).to have_http_status(:ok)
    expect(controller.current_user.app_type_id).to eq(@stored_app_type.id)

    get namespace_path(@other_app_type, '/masters/search')
    expect(response).to have_http_status(:ok)
    expect(controller.current_user.app_type_id).to eq(@other_app_type.id)
    expect(@user.reload.app_type_id).to eq(@stored_app_type.id)
  end

  it 'redirects an unprefixed HTML GET to the stored app namespace' do
    sign_in @user

    get '/masters/search'

    expect(response).to have_http_status(:found)
    expect(response).to redirect_to(namespace_path(@stored_app_type, '/masters/search'))
  end

  it 'returns to a namespaced destination after user sign-in' do
    destination = namespace_path(@stored_app_type, '/masters/search')
    get destination

    expect(response).to redirect_to('/users/sign_in')
    expect(session['user_return_to']).to eq(destination)
    expect(session['user_app_type_return_to']).to eq(destination)

    post '/users/sign_in', params: { user: { email: @user.email, password: @good_password } }

    expect(response).to have_http_status(:found)
    expect(URI.parse(response.location).path).to eq(destination)
  end

  it 'stores a namespaced PagesController destination before its direct sign-in redirect' do
    destination = namespace_path(@stored_app_type, '/pages/home')

    get destination

    expect(response).to redirect_to('/users/sign_in')
    expect(session['user_return_to']).to eq(destination)
  end

  it 'rejects an unprefixed UI POST with a 400 response' do
    sign_in @user

    post '/masters/create', params: { master: {} }

    expect(response).to have_http_status(:bad_request)
    expect(response.body).to include('app type namespace required')
  end

  it 'rejects an unprefixed UI JSON mutation even when use_app_type is supplied' do
    sign_in @user

    post '/masters/create.json', params: { master: {}, use_app_type: @other_app_type.id }

    expect(response).to have_http_status(:bad_request)
    expect(response.parsed_body).to include('message' => 'app type namespace required')
  end

  it 'rejects an unprefixed API mutation even when use_app_type is supplied' do
    post '/masters/create.json',
         params: { master: {}, use_app_type: @other_app_type.id }.merge(api_credentials)

    expect(response).to have_http_status(:bad_request)
    expect(response.parsed_body).to include('message' => 'app type namespace required')
  end

  it 'redirects an unprefixed token-authenticated GET into the stored app namespace' do
    get "/masters/#{@master.id}/player_contacts.json", params: api_credentials

    expect(response).to have_http_status(:found)
    expect(URI.parse(response.location).path)
      .to eq(namespace_path(@stored_app_type, "/masters/#{@master.id}/player_contacts.json"))
  end

  it 'uses the URL namespace for token-authenticated API requests' do
    get namespace_path(@other_app_type, "/masters/#{@master.id}/player_contacts.json"), params: api_credentials

    expect(response).to have_http_status(:ok)
  end

  it 'ignores use_app_type on API requests and does not persist it' do
    get namespace_path(@stored_app_type, "/masters/#{@master.id}/player_contacts.json"),
        params: api_credentials.merge(use_app_type: @other_app_type.id)

    expect(response).to have_http_status(:ok)
    expect(@user.reload.app_type_id).to eq(@stored_app_type.id)
  end

  it 'rejects an unavailable namespaced app type with 403 for JSON requests' do
    get namespace_path(@unavailable_app_type, '/masters.json'), params: api_credentials

    expect(response).to have_http_status(:forbidden)
  end

  it 'redirects an unavailable namespaced app type to the unprefixed home for HTML' do
    sign_in @user

    get namespace_path(@unavailable_app_type, '/masters/search')

    expect(response).to redirect_to('/')
    expect(flash[:warning]).to eq('This app is not available')
  end

  it 'fails closed for an unavailable UI use_app_type selector' do
    sign_in @user

    get '/masters/search', params: { use_app_type: @unavailable_app_type.name }

    expect(response).to redirect_to('/')
    expect(flash[:warning]).to eq('This app is not available')
    expect(User.find(@user.id).app_type_id).to eq(@stored_app_type.id)
  end

  it 'redirects numeric namespace identifiers to the canonical app type name on HTML GET' do
    sign_in @user

    get "/app_types/#{@stored_app_type.id}/masters/search"

    expect(response).to redirect_to(namespace_path(@stored_app_type, '/masters/search'))
  end

  it 'keeps the master index ETag distinct between app namespaces' do
    path = "/masters/#{@master.id}/player_contacts.json"
    get namespace_path(@stored_app_type, path),
        params: api_credentials.merge(cache_result: true)
    expect(response).to have_http_status(:ok)
    first_etag = response.headers['ETag']

    get namespace_path(@other_app_type, path),
        params: api_credentials.merge(cache_result: true)

    expect(response).to have_http_status(:ok)
    expect(response.headers['ETag']).not_to eq(first_etag)
  end

  it 'persists and redirects only for an explicit UI app type switch' do
    sign_in @user

    get namespace_path(@stored_app_type, '/masters/search'),
        params: { use_app_type: @other_app_type.name }

    expect(response).to redirect_to(namespace_path(@other_app_type, '/masters/search'))
    expect(@user.reload.app_type_id).to eq(@other_app_type.id)
  end

  it 'allows unprefixed shared template requests without namespace enforcement' do
    sign_in @user

    get "/pages/#{@master.id}/template"

    expect(response).to have_http_status(:ok)
  end

  it 'uses the namespace for app-specific template requests' do
    sign_in @user

    get namespace_path(@other_app_type, "/pages/#{@master.id}/template")

    expect(response).to have_http_status(:ok)
    expect(controller.current_user.app_type_id).to eq(@other_app_type.id)
    expect(User.find(@user.id).app_type_id).to eq(@stored_app_type.id)
  end
end

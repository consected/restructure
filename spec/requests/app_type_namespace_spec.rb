# frozen_string_literal: true

# These request specs verify namespaced app selection, navigation and controller context,
# fail-closed routing, per-app response caching, explicit UI app type persistence, and
# app-type-aware authentication and template request flows.
require 'rails_helper'

RSpec.describe 'app type namespace', type: :request, app_type_namespace: false do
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

  def api_credentials
    { user_email: @user.email, user_token: @user_token }
  end

  def create_spaced_app_type
    app_type = create_app_type(name: "test esign #{SecureRandom.hex(4)}", label: 'Spaced app')
    enable_user_app_access(app_type, @user)
    app_type
  end

  it 'isolates the effective app type across two namespaces in one user session' do
    sign_in @user

    get namespaced_path(@stored_app_type, '/masters/search')
    expect(response).to have_http_status(:ok)
    expect(controller.current_user.app_type_id).to eq(@stored_app_type.id)

    get namespaced_path(@other_app_type, '/masters/search')
    expect(response).to have_http_status(:ok)
    expect(controller.current_user.app_type_id).to eq(@other_app_type.id)
    expect(User.find(@user.id).read_attribute(:app_type_id)).to eq(@stored_app_type.id)
  end

  it 'authorizes writes using the request namespace after an explicit app switch' do
    sign_in @user
    setup_access :player_contacts, access: :create, user: @user, app_type: @stored_app_type
    setup_access :player_contacts, access: :read, user: @user, app_type: @other_app_type

    get namespaced_path(@stored_app_type, '/masters/search'),
        params: { use_app_type: @other_app_type.name }

    expect(response).to redirect_to(namespaced_path(@other_app_type, '/masters/search'))
    expect(User.find(@user.id).read_attribute(:app_type_id)).to eq(@other_app_type.id)

    data_in_a = "(617)555-#{SecureRandom.random_number(10_000).to_s.rjust(4, '0')}"
    post namespaced_path(@stored_app_type, "/masters/#{@master.id}/player_contacts.json"),
         params: { player_contact: { data: data_in_a, rec_type: 'phone', rank: 10 } }

    expect(response).to have_http_status(:ok)
    expect(controller.current_user.app_type_id).to eq(@stored_app_type.id)
    expect(@master.player_contacts.reload.find_by(data: data_in_a)).to be_present
    expect(controller.instance_variable_get(:@player_contact).current_user.app_type_id)
      .to eq(@stored_app_type.id)
    expect(User.find(@user.id).read_attribute(:app_type_id)).to eq(@other_app_type.id)

    data_in_b = "(617)555-#{SecureRandom.random_number(10_000).to_s.rjust(4, '0')}"
    post namespaced_path(@other_app_type, "/masters/#{@master.id}/player_contacts.json"),
         params: { player_contact: { data: data_in_b, rec_type: 'phone', rank: 10 } }

    expect(response).to have_http_status(:forbidden)
    expect(controller.current_user.app_type_id).to eq(@other_app_type.id)
    expect(@master.player_contacts.reload.find_by(data: data_in_b)).to be_nil
    expect(User.find(@user.id).read_attribute(:app_type_id)).to eq(@other_app_type.id)
  end

  it 'keeps namespace requests independent when another server changes the stored app type' do
    sign_in @user

    get namespaced_path(@stored_app_type, '/masters/search')
    expect(response).to have_http_status(:ok)
    expect(controller.current_user.app_type_id).to eq(@stored_app_type.id)

    # Bypass callbacks to simulate a raw app_type_id change made by another server.
    User.where(id: @user.id).update_all(app_type_id: @other_app_type.id) # rubocop:disable Rails/SkipsModelValidations
    get namespaced_path(@stored_app_type, '/masters/search')

    expect(response).to have_http_status(:ok)
    expect(controller.current_user.app_type_id).to eq(@stored_app_type.id)
    expect(User.find(@user.id).read_attribute(:app_type_id)).to eq(@other_app_type.id)

    # Bypass callbacks to simulate a raw app_type_id change made by another server.
    User.where(id: @user.id).update_all(app_type_id: nil) # rubocop:disable Rails/SkipsModelValidations
    get namespaced_path(@stored_app_type, '/masters/search')

    expect(response).to have_http_status(:ok)
    expect(controller.current_user.app_type_id).to eq(@stored_app_type.id)
    expect(User.find(@user.id).read_attribute(:app_type_id)).to be_nil
  end

  it 'gives the client the effective app type id rather than the stored column' do
    sign_in @user

    get namespaced_path(@other_app_type, '/masters/search')

    expect(response.body).to include("\"app_type_id\":#{@other_app_type.id}")
  end

  it 'uses the namespaced app type when building navigation' do
    sign_in @user
    add_app_config(@stored_app_type, 'menu research label', 'Stored app navigation')
    add_app_config(@other_app_type, 'menu research label', 'Namespaced app navigation')

    get namespaced_path(@other_app_type, '/masters/search')

    expect(response).to have_http_status(:ok)
    nav_labels = controller.instance_variable_get(:@primary_navs).pluck(:label)
    expect(nav_labels).to include('Namespaced app navigation')
    expect(nav_labels).not_to include('Stored app navigation')
    expect(User.find(@user.id).read_attribute(:app_type_id)).to eq(@stored_app_type.id)
  end

  it 'uses the namespaced app type for the help index' do
    sign_in @user

    get namespaced_path(@other_app_type, '/help')

    expect(response).to have_http_status(:found)
    expect(URI.parse(response.location).path)
      .to include("/help/app_reference/#{@other_app_type.name.id_underscore}/")
    expect(User.find(@user.id).read_attribute(:app_type_id)).to eq(@stored_app_type.id)
  end

  it 'uses the namespaced app type when filtering import models' do
    sign_in @user
    [@stored_app_type, @other_app_type].each do |app_type|
      Admin::UserAccessControl.create!(
        user: @user, app_type:, resource_type: :general, resource_name: 'import_csv',
        access: :read, current_admin: @admin
      )
    end
    expect(Imports::Import).to receive(:accepts_models)
      .with(instance_of(User)).and_wrap_original do |original, user|
        expect(user.app_type_id).to eq(@other_app_type.id)
        original.call(user)
      end

    get namespaced_path(@other_app_type, '/imports/imports')

    expect(response).to have_http_status(:ok)
    expect(User.find(@user.id).read_attribute(:app_type_id)).to eq(@stored_app_type.id)
  end

  it 'rejects an unavailable app type on the help endpoint' do
    sign_in @user

    get namespaced_path(@unavailable_app_type, '/help')

    expect(response).to redirect_to('/')
    expect(flash[:warning]).to eq('This app is not available')
  end

  it 'rejects an unavailable app type on the imports endpoint' do
    sign_in @user

    get namespaced_path(@unavailable_app_type, '/imports/imports')

    expect(response).to redirect_to('/')
    expect(flash[:warning]).to eq('This app is not available')
  end

  it 'redirects an unprefixed HTML GET to the stored app namespace' do
    sign_in @user

    get '/masters/search'

    expect(response).to have_http_status(:found)
    expect(response).to redirect_to(namespaced_path(@stored_app_type, '/masters/search'))
  end

  # HEAD is a safe method that is routed like GET, so it must not be treated as a write
  it 'redirects an unprefixed HEAD like a GET instead of rejecting it as a write' do
    sign_in @user

    head '/masters/search'

    expect(response).to have_http_status(:found)
    expect(response).to redirect_to(namespaced_path(@stored_app_type, '/masters/search'))
  end

  it 'redirects and serves spaced app type names using an encoded namespace segment' do
    app_type = create_spaced_app_type
    @user.persist_app_type!(app_type.id)
    sign_in @user

    get '/masters/search', params: { nav_q_id: @master.id }

    expect(response).to have_http_status(:found)
    expect(URI.parse(response.location).path).to eq(namespaced_path(app_type, '/masters/search'))
    expect(response.location).not_to include(' ')
    expect(URI.parse(response.location).query).to include("nav_q_id=#{@master.id}")

    get URI.parse(response.location).request_uri

    expect(response).to have_http_status(:ok)
    expect(controller.current_user.app_type_id).to eq(app_type.id)
  end

  it 'canonicalizes numeric namespaces for spaced app types without redirect loops' do
    app_type = create_spaced_app_type
    sign_in @user

    get "/app_types/#{app_type.id}/masters/search"

    expect(response).to have_http_status(:found)
    expect(URI.parse(response.location).path).to eq(namespaced_path(app_type, '/masters/search'))
    expect(response.location).not_to include(' ')

    get URI.parse(response.location).request_uri

    expect(response).to have_http_status(:ok)
    expect(controller.current_user.app_type_id).to eq(app_type.id)
  end

  it 'returns to a namespaced destination after user sign-in' do
    destination = namespaced_path(@stored_app_type, '/masters/search')
    get destination

    expect(response).to redirect_to('/users/sign_in')
    expect(session['user_return_to']).to eq(destination)
    expect(session['user_app_type_return_to']).to eq(destination)

    post '/users/sign_in', params: { user: { email: @user.email, password: @good_password } }

    expect(response).to have_http_status(:found)
    expect(URI.parse(response.location).path).to eq(destination)
  end

  it 'stores a namespaced PagesController destination before its direct sign-in redirect' do
    destination = namespaced_path(@stored_app_type, '/pages/home')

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
      .to eq(namespaced_path(@stored_app_type, "/masters/#{@master.id}/player_contacts.json"))
  end

  it 'uses the URL namespace for token-authenticated API requests' do
    get namespaced_path(@other_app_type, "/masters/#{@master.id}/player_contacts.json"), params: api_credentials

    expect(response).to have_http_status(:ok)
  end

  it 'ignores use_app_type on API requests and does not persist it' do
    get namespaced_path(@stored_app_type, "/masters/#{@master.id}/player_contacts.json"),
        params: api_credentials.merge(use_app_type: @other_app_type.id)

    expect(response).to have_http_status(:ok)
    expect(@user.reload.app_type_id).to eq(@stored_app_type.id)
  end

  it 'interleaves token API and browser requests without sharing app context' do
    sign_in @user
    headers = { 'X-User-Email' => @user.email, 'X-User-Token' => @user_token }
    api_path = "/masters/#{@master.id}/player_contacts.json"

    get namespaced_path(@stored_app_type, api_path),
        params: { use_app_type: @other_app_type.id }, headers: headers

    expect(response).to have_http_status(:ok)
    expect(controller.current_user.app_type_id).to eq(@stored_app_type.id)
    expect(User.find(@user.id).read_attribute(:app_type_id)).to eq(@stored_app_type.id)

    get namespaced_path(@other_app_type, '/masters/search')

    expect(response).to have_http_status(:ok)
    expect(controller.current_user.app_type_id).to eq(@other_app_type.id)
    expect(User.find(@user.id).read_attribute(:app_type_id)).to eq(@stored_app_type.id)

    get namespaced_path(@other_app_type, api_path),
        params: { use_app_type: @stored_app_type.id }, headers: headers

    expect(response).to have_http_status(:ok)
    expect(controller.current_user.app_type_id).to eq(@other_app_type.id)
    expect(User.find(@user.id).read_attribute(:app_type_id)).to eq(@stored_app_type.id)

    post '/masters/create.json',
         params: { master: {}, use_app_type: @other_app_type.id },
         headers: headers

    expect(response).to have_http_status(:bad_request)
    expect(response.parsed_body).to include('message' => 'app type namespace required')
  end

  it 'rejects an unavailable namespaced app type with 403 for JSON requests' do
    get namespaced_path(@unavailable_app_type, '/masters.json'), params: api_credentials

    expect(response).to have_http_status(:forbidden)
  end

  it 'redirects an unavailable namespaced app type to the unprefixed home for HTML' do
    sign_in @user

    get namespaced_path(@unavailable_app_type, '/masters/search')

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

    expect(response).to redirect_to(namespaced_path(@stored_app_type, '/masters/search'))
  end

  it 'keeps the master index ETag distinct between app namespaces' do
    path = "/masters/#{@master.id}/player_contacts.json"
    get namespaced_path(@stored_app_type, path),
        params: api_credentials.merge(cache_result: true)
    expect(response).to have_http_status(:ok)
    first_a_etag = response.headers['ETag']

    get namespaced_path(@other_app_type, path),
        params: api_credentials.merge(cache_result: true)

    expect(response).to have_http_status(:ok)
    b_etag = response.headers['ETag']
    expect(b_etag).not_to eq(first_a_etag)

    get namespaced_path(@stored_app_type, path),
        params: api_credentials.merge(cache_result: true)

    expect(response).to have_http_status(:ok)
    expect(response.headers['ETag']).to eq(first_a_etag)
  end

  it 'persists and redirects only for an explicit UI app type switch' do
    sign_in @user

    get namespaced_path(@stored_app_type, '/masters/search'),
        params: { use_app_type: @other_app_type.name }

    expect(response).to redirect_to(namespaced_path(@other_app_type, '/masters/search'))
    expect(@user.reload.app_type_id).to eq(@other_app_type.id)
  end

  it 'sends a configured logo link to another app through its namespace' do
    sign_in @user
    add_app_config(@stored_app_type, 'logo link', namespaced_path(@other_app_type, '/masters'))

    get namespaced_path(@stored_app_type, '/pages/home')

    expect(response).to redirect_to(namespaced_path(@other_app_type, '/masters'))
    expect(User.find(@user.id).read_attribute(:app_type_id)).to eq(@stored_app_type.id)
  end

  it 'orders app type resolution and navigation after user authentication' do
    callbacks = UserBaseController._process_action_callbacks
                                  .select { |callback| callback.kind == :before }
                                  .map(&:filter)

    expect(callbacks.index(:authenticate_user!)).to be < callbacks.index(:setup_current_app_type)
    expect(callbacks.index(:setup_current_app_type)).to be < callbacks.index(:setup_navs)
  end

  it 'does not redirect when no_redirect selects an already-active spaced app namespace' do
    app_type = create_spaced_app_type
    sign_in @user

    get namespaced_path(app_type, '/masters/search'),
        params: { use_app_type: app_type.name, no_redirect: true }

    expect(response).to have_http_status(:ok)
    expect(controller.current_user.app_type_id).to eq(app_type.id)
    expect(User.find(@user.id).read_attribute(:app_type_id)).to eq(app_type.id)
  end

  it 'redirects an unprefixed user template request into the stored app namespace' do
    sign_in @user

    get "/pages/#{@master.id}/template"

    expect(response).to redirect_to(namespaced_path(@stored_app_type, "/pages/#{@master.id}/template"))
  end

  it 'serves an unprefixed template request for an admin-only session' do
    @admin, = create_admin
    sign_in @admin, scope: :admin

    get "/pages/#{@master.id}/template"

    expect(response).to have_http_status(:ok)
  end

  it 'serves an unprefixed template request for an admin and matching user' do
    @admin, = create_admin
    matching_user, = create_user(nil, '', email: @admin.email, app_type: @stored_app_type)
    sign_in @admin, scope: :admin
    sign_in matching_user, scope: :user

    get "/pages/#{@master.id}/template"

    expect(response).to have_http_status(:ok)
  end

  it 'uses the namespace for app-specific template requests' do
    sign_in @user

    get namespaced_path(@other_app_type, "/pages/#{@master.id}/template")

    expect(response).to have_http_status(:ok)
    expect(controller.current_user.app_type_id).to eq(@other_app_type.id)
    expect(User.find(@user.id).app_type_id).to eq(@stored_app_type.id)
  end

  it 'rejects an unavailable namespaced template request' do
    sign_in @user

    get namespaced_path(@unavailable_app_type, "/pages/#{@master.id}/template")

    expect(response).to redirect_to('/')
    expect(flash[:warning]).to eq('This app is not available')
  end

  it 'returns an inaccessible namespaced sign-in destination to the unprefixed home with a warning' do
    destination = namespaced_path(@unavailable_app_type, '/masters/search')

    get destination

    expect(response).to redirect_to('/users/sign_in')
    expect(session['user_return_to']).to eq(destination)
    expect(session['user_app_type_return_to']).to eq(destination)

    post '/users/sign_in', params: { user: { email: @user.email, password: @good_password } }

    expect(response).to have_http_status(:found)
    expect(URI.parse(response.location).path).to eq(destination)

    get URI.parse(response.location).request_uri

    expect(response).to redirect_to('/')
    expect(flash[:warning]).to eq('This app is not available')
  end

  it 'rejects namespaced sign-in and MFA routes' do
    get namespaced_path(@stored_app_type, '/users/sign_in')
    expect(response).to have_http_status(:not_found)

    get namespaced_path(@stored_app_type, '/mfa/step1')
    expect(response).to have_http_status(:not_found)
  end
end

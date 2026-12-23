# frozen_string_literal: true

# These request specs verify that admin home and admin resources stay unprefixed,
# while namespaced requests cannot bypass proxy protections for shared routes.
require 'rails_helper'

RSpec.describe 'admin home URL namespace', type: :request, app_type_namespace: false do
  include ModelSupport
  include MasterSupport

  before do
    @admin, = create_admin
    @app_type = Admin::AppType.active.first
    @user, = create_user(nil, '', email: @admin.email, app_type: @app_type, create_master: true)
  end

  def sign_in_admin_and_user
    sign_in @admin, scope: :admin
    sign_in @user, scope: :user
  end

  it 'renders the admin index from the unprefixed admin home route' do
    sign_in @admin, scope: :admin

    get '/admin/home'

    expect(response).to have_http_status(:ok)
    expect(response.body).to include(@app_type.label)
    expect(response).not_to be_redirect
  end

  it 'redirects root and namespaced roots to admin home for an admin-only session' do
    sign_in @admin, scope: :admin

    get '/'
    expect(response).to redirect_to('/admin/home')

    get "/app_types/#{@app_type.name}/"
    expect(response).to redirect_to('/admin/home')

    get '/app_types/not-a-real-app/'
    expect(response).to redirect_to('/admin/home')
  end

  it 'redirects namespaced roots to admin home when an admin and user are signed in' do
    sign_in_admin_and_user

    get "/app_types/#{@app_type.name}/"

    expect(response).to redirect_to('/admin/home')
  end

  it 'rejects namespaced admin and authentication routes before reaching Rails' do
    sign_in_admin_and_user

    get "/app_types/#{@app_type.name}/admin/master_records"
    expect(response).to have_http_status(:not_found)
    expect(response.body).not_to include('Master Records')

    get "/app_types/#{@app_type.name}/users/sign_in"
    expect(response).to have_http_status(:not_found)

    post "/app_types/#{@app_type.name}/mfa/step1"
    expect(response).to have_http_status(:not_found)
    expect(response.body).not_to include('admin')
  end

  it 'continues to serve unprefixed admin routes' do
    sign_in @admin, scope: :admin

    get '/admin/master_records'

    expect(response).to have_http_status(:ok)
  end

  it 'keeps admin home links unprefixed and points the navbar admin link to admin home' do
    sign_in_admin_and_user

    get '/admin/home'
    expect(response).to have_http_status(:ok)
    admin_links = response.parsed_body.css('a[href]').pluck('href')
    namespaced_links = admin_links.select { |link| link.start_with?('/app_types/') }
    expect(namespaced_links).to be_empty, "Unexpected namespaced admin links: #{namespaced_links.inspect}"

    get "/app_types/#{@app_type.name}/masters/search"
    expect(response).to have_http_status(:ok)
    user_page = response.parsed_body
    admin_panel_link = user_page.at_css('.logged-in-as-admin a.btn-warning')
    expect(admin_panel_link&.[]('href')).to eq('/admin/home')
    admin_logout_link = user_page.at_css('.logged-in-as-admin a.btn-danger')
    expect(admin_logout_link&.[]('href')).to eq('/admins/sign_out')
    admin_password_link = user_page.css('a').find do |link|
      link.text.strip == 'admin password'
    end
    expect(admin_password_link&.[]('href')).to eq('/admins/edit')
  end
end

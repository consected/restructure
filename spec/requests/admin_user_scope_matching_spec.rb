# frozen_string_literal: true

# Regression coverage for issue #1664: admin and user scopes must represent the
# same active account when both are signed in, and mismatched sessions must not
# be allowed to coexist.
require 'rails_helper'

RSpec.describe 'admin and user session matching', type: :request do
  include UserSupport

  before do
    change_setting('TwoFactorAuthDisabledForUser', true)
    change_setting('TwoFactorAuthDisabledForAdmin', true)

    @admin, @admin_password = create_admin
    @other_user, @other_user_password = create_user(email: "different-#{SecureRandom.hex(6)}@testing.com")
    @matching_user, @matching_user_password = create_user(email: @admin.email)

    [@admin, @other_user, @matching_user].each do |account|
      account.update!(otp_required_for_login: false, new_two_factor_auth_code: false)
    end
  end

  it 'rejects admin sign-in when a different user is signed in without signing out the user' do
    post_user_sign_in(@other_user, @other_user_password)

    post_admin_sign_in(@admin, @admin_password)

    expect(response).to be_redirect
    expect(flash[:alert]).to include('different email')
    expect(controller.request.env['warden'].user(:admin)).to be_nil

    follow_redirect!

    expect(response.body).to include('different email')
    expect(controller.current_admin).to be_nil
    expect(controller.current_user).to eq(@other_user)
  end

  it 'rejects user sign-in when a different admin is signed in without signing out the admin' do
    sign_in @admin, scope: :admin

    post_user_sign_in(@other_user, @other_user_password)

    expect(response).to be_redirect
    expect(flash[:alert]).to include('different email')

    follow_redirect!

    expect(response.body).to include('different email')
    expect(controller.current_admin).to eq(@admin)
    expect(controller.current_user).to be_nil
  end

  it 'keeps the admin signed in with a warning on an admin request when an existing session has a different user' do
    login_as @admin, scope: :admin, run_callbacks: false
    login_as @other_user, scope: :user, run_callbacks: false

    get '/admin/app_types/components_panel'

    expect(response).to have_http_status(:ok)
    expect(flash[:alert]).to include('different email')
    expect(controller.current_admin).to eq(@admin)
    expect(controller.current_user).to eq(@other_user)
  end

  it 'uses the signed-in matching user instance for admin requests' do
    sign_in @admin, scope: :admin
    sign_in @matching_user, scope: :user

    get '/admin/app_types/components_panel'

    expect(response).to have_http_status(:ok)
    request_user = controller.current_user
    expect(controller.current_admin.matching_user).to be(request_user)

    sign_out @matching_user
    get '/admin/app_types/components_panel'

    expect(controller.current_user).to be_nil
    expect(controller.current_admin.matching_user).to eq(@matching_user)
    expect(controller.current_admin.matching_user).not_to be(request_user)
  end

  it 'continues loading the matching user by email when no user is signed in' do
    sign_in @admin, scope: :admin

    get '/admin/app_types/components_panel'

    expect(response).to have_http_status(:ok)
    expect(controller.current_user).to be_nil
    expect(controller.current_admin.matching_user).to eq(@matching_user)
  end

  it 'does not treat an inactive user with the same email as a match' do
    @matching_user.update!(disabled: true, current_admin: @admin)
    login_as @admin, scope: :admin, run_callbacks: false
    login_as @matching_user, scope: :user, run_callbacks: false

    get '/admin/app_types/components_panel'

    expect(flash[:alert]).to include('different email')
    expect(controller.current_admin).to eq(@admin)
    expect(controller.current_admin.matching_user).not_to be(@matching_user)
  end

  it 'allows admin sign-in when the signed-in user has the same email' do
    post_user_sign_in(@matching_user, @matching_user_password)

    post_admin_sign_in(@admin, @admin_password)

    expect(controller.request.env['warden'].user(:admin)).to eq(@admin)
    expect(controller.request.env['warden'].user(:user)).to eq(@matching_user)
  end

  it 'allows user sign-in when the signed-in admin has the same email' do
    sign_in @admin, scope: :admin

    post_user_sign_in(@matching_user, @matching_user_password)

    expect(controller.request.env['warden'].user(:admin)).to eq(@admin)
    expect(controller.request.env['warden'].user(:user)).to eq(@matching_user)
  end

  it 'disables the app type selector on a mismatch, set to the matching user app type, with a popover warning' do
    login_as @admin, scope: :admin, run_callbacks: false
    login_as @other_user, scope: :user, run_callbacks: false

    get '/admin/app_types'

    expect(response).to have_http_status(:ok)
    page = response.parsed_body
    select = page.at_css('#use_app_type_select')
    expect(select['disabled']).to be_present
    expect(select.at_css('option[selected]')['value']).to eq(@matching_user.app_type_id.to_s)
    expect(page.at_css('.glyphicon-alert[data-toggle="popover"]')).to be_present
  end

  private

  def post_user_sign_in(user, password)
    post '/users/sign_in', params: { user: { email: user.email, password: } }
  end

  def post_admin_sign_in(admin, password)
    post "/admins/sign_in?secure_entry=#{SecureAdminEntry}",
         params: { admin: { email: admin.email, password: } }
  end
end

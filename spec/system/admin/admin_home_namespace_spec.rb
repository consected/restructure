# frozen_string_literal: true

require 'rails_helper'

# These system specs verify that the admin panel button and admin navigation always
# leave an app-type namespace, including when the same admin uses multiple app tabs.
describe 'admin home URL namespace', js: true, driver: $browser_driver do # rubocop:disable Style/GlobalVars
  include ModelSupport
  include AdminActionsSetup
  include FeatureSupport

  before(:all) do
    change_setting('TwoFactorAuthDisabledForUser', true)
    change_setting('TwoFactorAuthDisabledForAdmin', false)
    SetupHelper.feature_setup

    @admin_password = make_an_admin
    app_type = Admin::AppType.active.first
    create_admin_matching_user(app_type_name: app_type.name)
    @user_password = @good_password
    @app_type_a = @user.app_type
    @app_type_b = create_app_type(name: "admin-home-#{SecureRandom.hex(3)}", label: 'Admin Home B')
    enable_user_app_access(@app_type_b, @user)
  end

  def sign_in_admin_and_user
    @good_email = @user.email
    @good_password = @user_password
    login

    @good_email = @admin.email
    @good_password = @admin_password
    admin_sign_in_with_2fa
  end

  def visit_app_search(app_type)
    visit "/app_types/#{app_type.name}/masters/search"
    finish_page_loading
    expect(page.current_path).to eq("/app_types/#{app_type.name}/masters/search")
  end

  it 'opens admin home from a namespaced user page and keeps admin links unprefixed' do
    sign_in_admin_and_user
    visit_app_search(@app_type_a)

    expect(URI.parse(page.find_link('admin panel')[:href]).path).to eq('/admin/home')
    click_link 'admin panel'
    finish_page_loading

    expect(page.current_path).to eq('/admin/home')
    expect(page).to have_text(@app_type_a.label)
    links = page.all(:link).pluck(:href)
    expect(links.none? { |link| link.start_with?('/app_types/') }).to be(true)

    click_link 'App Types'
    finish_page_loading
    expect(page.current_path).to start_with('/admin/app_types')
    expect(page.current_path).not_to start_with('/app_types/')
  end

  it 'opens unprefixed admin home from each app namespace in separate windows' do
    sign_in_admin_and_user
    visit_app_search(@app_type_a)
    first_window = page.current_window
    second_window = open_new_window

    begin
      within_window(second_window) do
        visit_app_search(@app_type_b)
        expect(URI.parse(page.find_link('admin panel')[:href]).path).to eq('/admin/home')
        click_link 'admin panel'
        finish_page_loading
        expect(page.current_path).to eq('/admin/home')
      end

      within_window(first_window) do
        visit_app_search(@app_type_a)
        expect(URI.parse(page.find_link('admin panel')[:href]).path).to eq('/admin/home')
        click_link 'admin panel'
        finish_page_loading
        expect(page.current_path).to eq('/admin/home')
      end
    ensure
      if page.driver.browser.window_handles.include?(second_window.handle)
        page.driver.browser.switch_to.window(second_window.handle)
        page.driver.browser.close
      end
      page.driver.browser.switch_to.window(first_window.handle)
    end
  end
end

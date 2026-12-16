# frozen_string_literal: true

require 'rails_helper'

# Purpose (follow-up to issues #1279 / #1270): reproduce through the UI the "missing master
# panel tabs" defect reported in production after release 9.46.3, and verify the fix.
#
# Root cause: Admin::UserAccessControl.viewable_tables cached its result in Rails.cache
# WITHOUT the user's current app_type_id in the cache key. When a user switched app type
# within a single session (current_sign_in_at unchanged, no access control rows modified),
# the previous app type's cached viewable tables were returned. The master panel tab
# filtering (app/views/masters/_search_results_master_tabs.html.erb) then dropped panels
# whose resources were not viewable in the PREVIOUS app type, so tabs were missing from
# the master record details. The incomplete render was baked into the compiled Handlebars
# template files, making the problem persist.
#
# Before PR #1271 (issue #1270), every User save (sign-in tracking, app type switches)
# cleared the whole Rails cache, which hid the under-scoped cache key. Rolling production
# back to 9.46.2 therefore made the symptom disappear without fixing the actual defect.
#
# These system specs exercise the full stack (viewable_tables caching, template
# generation, Handlebars compilation and client-side rendering) in single examples that:
# - switch a user between two app types and verify the correct tabs are shown in each
# - verify the navbar switch and all master/search/tab navigation retain the URL namespace
# - interleave app-specific panel writes across two browser tabs while the stored app type changes
# - switch between two users with different access and verify per-user tabs are correct
# - (issue #1400 Phase 1) repeat logins/app-loads across multiple users as SMOKE coverage
#   that widening the UAC/role cache-key scope to include app_type_id: nil rows did not
#   break ordinary multi-user template loading. It is NOT a regression test for the
#   global-row cache-key fix itself (that is spec/helpers/application_helper_spec.rb's
#   'changes the full cache key when a global access-control timestamp changes' example) -
#   this example would pass identically before and after that fix.
describe 'master panel tabs across app type and user switches', js: true, driver: $browser_driver do
  include ModelSupport
  include MasterDataSupport
  include FeatureSupport
  include DynamicModelSupport

  PanelA = 'test-ats-panel-a'
  PanelB = 'test-ats-panel-b'
  PanelC = 'test-ats-panel-c'

  def set_up_feature
    change_setting('TwoFactorAuthDisabledForUser', true)
    change_setting('TwoFactorAuthDisabledForAdmin', true)
    change_setting('AllowDynamicMigrations', true)
    SetupHelper.feature_setup

    @admin, @admin_password = create_admin

    ms = Master.no_temporary_masters
    create_data_set_outside_tx if ms.count == 0 || ms.first.nil? || ms.first.id < 1

    @master = Master.no_temporary_masters.first
    @master_id = @master.id
    expect(@master_id).to be > 0

    # User 1 on app type A, later granted access to app type B too
    @user1, @user1_password = create_user(create_master: true)
    @app_type_a = @user1.app_type
    expect(@app_type_a).not_to be nil

    @app_type_b = create_app_type(name: "ats_test_b_#{SecureRandom.hex(3)}", label: 'ATS Test B')
    enable_user_app_access @app_type_b, @user1

    # User 2 on app type A only, with different table access from user 1
    @user2, @user2_password = create_user
    expect(@user2.app_type_id).to eq @app_type_a.id
  end

  # Create (or re-create) a test DynamicModel used in the resource panels
  def setup_dm_resource(table_name, label)
    class_name = table_name.singularize.camelize.to_sym
    DynamicModel.active.where(table_name:).reload.each { |dm| dm.disable!(@admin) }
    DynamicModel.send(:remove_const, class_name) if DynamicModel.const_defined?(class_name, false)

    DynamicModel.create!(
      current_admin: @admin,
      name: label,
      schema_name: 'dynamic_test',
      table_name:,
      category: :details,
      field_list: 'description',
      options: <<~YAML,
        default:
          field_options:
            description:
              edit_as:
                field_type: notes
              format: plain
      YAML
      primary_key_name: 'id',
      foreign_key_name: 'master_id'
    )
  end

  # Create a master panel page layout containing the given resources for an app type
  def create_resource_panel(app_type:, panel_name:, panel_label:, resources:)
    disable_active_panel_layout(panel_name, app_type:)
    resource_list = resources.map { |r| "    - #{r}" }.join("\n")
    options_yaml = <<~YAML
      contains:
        resources:
      #{resource_list}
    YAML
    Admin::PageLayout.create!(
      current_admin: @admin,
      app_type_id: app_type.id,
      layout_name: 'master',
      panel_name:,
      panel_label:,
      panel_position: 200,
      options: options_yaml
    )
  end

  def login_as(user, password)
    @user = User.find(user.id)
    @active_app_type = @user.app_type
    @good_email = @user.email
    @good_password = password
    login
  end

  def app_namespace(app_type)
    "/app_types/#{app_type.name}"
  end

  # Switch the current user's app type through the navbar app selector,
  # exactly as a real user would
  def switch_app_type(app_type)
    finish_page_loading
    expect(page).to have_css('#use_app_type_select')
    find('#use_app_type_select').find("option[value='#{app_type.id}']").select_option
    # The selector submits use_app_type; the server persists it and redirects into its namespace.
    expect(page).to have_css("#use_app_type_select[data-app-type-id='#{app_type.id}']", wait: 30)
    @active_app_type = app_type
    expect(page.current_path).to start_with("#{app_namespace(app_type)}/")
    finish_page_loading
  end

  # Navigate to the master record search result and expand it so tabs are rendered
  def expand_test_master
    visit "#{app_namespace(@active_app_type)}/masters/search?utf8=%E2%9C%93&nav_q_id=#{@master_id}"
    dismiss_modal
    finish_page_loading
    expect(page.current_path).to start_with("#{app_namespace(@active_app_type)}/")
    expect(page).to have_css("#master-#{@master_id}")
    expand_master_record(master_id: @master_id)
    finish_page_loading
  end

  def open_app_panel(panel_name)
    tab = find("a[data-panel-tab='#{panel_name}']", wait: 15)
    target = tab['data-target']
    expect(target).to be_present

    scroll_into_view(tab)
    tab.click unless page.has_css?("#{target}.collapse.in", visible: :all, wait: 0)
    finish_page_loading
    expect(page).to have_css("#{target}.collapse.in", wait: 15)
  end

  def create_panel_record(panel_name:, table_name:, description:)
    open_app_panel(panel_name)
    add_button = find("a.add-item-button[href*='dynamic_model/#{table_name}/new']", wait: 15)
    scroll_into_view(add_button)
    add_button.click

    form_selector = "form.new_dynamic_model_#{table_name.singularize}"
    expect(page).to have_css(form_selector, wait: 15)
    within(form_selector) do
      finish_form_formatting
      fill_in_field('description', description)
      click_button 'Save'
    end
    expect(page).not_to have_css(form_selector, wait: 15)
    finish_page_loading

    @master.public_send("dynamic_model__#{table_name}")
           .reload.find_by!(description:)
  end

  def expect_app_context(app_type)
    expect(page.current_path).to start_with("#{app_namespace(app_type)}/")
    expect(page).to have_css("body.app-type-name-#{app_type.name.id_hyphenate}")
  end

  before(:all) do
    set_up_feature

    # App type A panels:
    # - PanelA contains a dynamic model viewable only by user 1
    # - PanelC contains a dynamic model viewable only by user 2
    @dm_a = setup_dm_resource('test_ats_a_recs', 'Test ATS A Rec')
    @dm_c = setup_dm_resource('test_ats_c_recs', 'Test ATS C Rec')
    # App type B panel:
    # - PanelB contains a dynamic model viewable by user 1 in app type B only
    @dm_b = setup_dm_resource('test_ats_b_recs', 'Test ATS B Rec')

    create_resource_panel app_type: @app_type_a, panel_name: PanelA, panel_label: 'ATS Panel A',
                          resources: ['dynamic_model__test_ats_a_recs']
    create_resource_panel app_type: @app_type_a, panel_name: PanelC, panel_label: 'ATS Panel C',
                          resources: ['dynamic_model__test_ats_c_recs']
    create_resource_panel app_type: @app_type_b, panel_name: PanelB, panel_label: 'ATS Panel B',
                          resources: ['dynamic_model__test_ats_b_recs']

    # User 1 access: DM A in app type A; DM B in app type B (created directly since
    # setup_access validates has_access_to? against the user's current app type)
    setup_access :dynamic_model__test_ats_a_recs, user: @user1, app_type: @app_type_a
    Admin::UserAccessControl.create! app_type: @app_type_b, resource_type: :table,
                                     resource_name: 'dynamic_model__test_ats_b_recs',
                                     access: :create, user: @user1, current_admin: @admin

    # User 2 access: DM C in app type A only
    setup_access :dynamic_model__test_ats_c_recs, user: @user2, app_type: @app_type_a

    Rails.application.routes_reloader.reload!
  end

  after(:all) do
    disable_active_panel_layout(PanelA, app_type: @app_type_a)
    disable_active_panel_layout(PanelC, app_type: @app_type_a)
    disable_active_panel_layout(PanelB, app_type: @app_type_b, reload_routes: true)
  end

  it 'shows the correct master panel tabs when a user switches app types within a session' do
    login_as @user1, @user1_password

    # App type A: PanelA tab shown; PanelB is for app type B; PanelC is not accessible to user 1
    expand_test_master
    expect(page).to have_css("a[data-panel-tab='#{PanelA}']", wait: 15)
    expect(page).not_to have_css("a[data-panel-tab='#{PanelB}']")
    expect(page).not_to have_css("a[data-panel-tab='#{PanelC}']")

    # Switch to app type B within the same session.
    # Previously the stale cached viewable tables of app type A filtered out PanelB's
    # resources, so the PanelB tab was missing from the master record details.
    switch_app_type @app_type_b
    expand_test_master
    expect(page).to have_css("a[data-panel-tab='#{PanelB}']", wait: 15)
    expect(page).not_to have_css("a[data-panel-tab='#{PanelA}']")

    # Switch back to app type A and check the original tabs are restored
    switch_app_type @app_type_a
    expand_test_master
    expect(page).to have_css("a[data-panel-tab='#{PanelA}']", wait: 15)
    expect(page).not_to have_css("a[data-panel-tab='#{PanelB}']")
  end

  it 'keeps search, master links, and panel navigation in the active namespace' do
    login_as @user1, @user1_password
    expand_test_master

    expect(page.current_path).to include("#{app_namespace(@app_type_a)}/masters/search")
    expect(page).to have_css("a[data-panel-tab='#{PanelA}']")

    visit "#{app_namespace(@app_type_a)}/masters/#{@master_id}"
    finish_page_loading
    expect(page).to have_current_path("#{app_namespace(@app_type_a)}/masters/#{@master_id}")

    expand_test_master
    panel_tab = find("a[data-panel-tab='#{PanelA}']")
    scroll_into_view(panel_tab)
    panel_tab.click
    finish_page_loading
    expect(page.current_path).to include("#{app_namespace(@app_type_a)}/masters/search")
    expect(page).to have_css("a[data-panel-tab='#{PanelA}']")
    expect(page).to have_css("#master-#{@master_id}-main-container")
  end

  it 'keeps two app namespaces independent when requests interleave across browser tabs' do
    login_as @user1, @user1_password
    expand_test_master
    expect_app_context(@app_type_a)
    expect(page).to have_css("a[data-panel-tab='#{PanelA}']")

    original_window = page.current_window
    second_window = nil

    begin
      second_window = open_new_window
      within_window(second_window) do
        @active_app_type = @app_type_a
        visit "#{app_namespace(@app_type_a)}/masters/search?utf8=%E2%9C%93&nav_q_id=#{@master_id}"
        finish_page_loading
        expect_app_context(@app_type_a)

        # This is the only browser action in the example that persists a new app type.
        switch_app_type @app_type_b
        expect_app_context(@app_type_b)
        expand_test_master
        expect(page).to have_css("a[data-panel-tab='#{PanelB}']")
        expect(page).not_to have_css("a[data-panel-tab='#{PanelA}']")

        b_description = "browser b #{SecureRandom.hex(4)}"
        b_record = create_panel_record(panel_name: PanelB, table_name: 'test_ats_b_recs',
                                       description: b_description)
        expect(b_record.master_id).to eq(@master_id)
        expect(User.find(@user1.id).read_attribute(:app_type_id)).to eq(@app_type_b.id)
      end

      within_window(original_window) do
        @active_app_type = @app_type_a
        expand_test_master
        expect_app_context(@app_type_a)
        expect(page).to have_css("a[data-panel-tab='#{PanelA}']")
        expect(page).not_to have_css("a[data-panel-tab='#{PanelB}']")

        a_description = "browser a #{SecureRandom.hex(4)}"
        a_record = create_panel_record(panel_name: PanelA, table_name: 'test_ats_a_recs',
                                       description: a_description)
        expect(a_record.master_id).to eq(@master_id)
        expect(User.find(@user1.id).read_attribute(:app_type_id)).to eq(@app_type_b.id)
      end

      # Model a different server updating the shared column between browser requests.
      User.where(id: @user1.id).update_all(app_type_id: @app_type_a.id) # rubocop:disable Rails/SkipsModelValidations

      within_window(original_window) do
        @active_app_type = @app_type_a
        expand_test_master
        expect_app_context(@app_type_a)
        expect(page).to have_css("a[data-panel-tab='#{PanelA}']")
        expect(page).not_to have_css("a[data-panel-tab='#{PanelB}']")
        open_app_panel(PanelA)
        expect(User.find(@user1.id).read_attribute(:app_type_id)).to eq(@app_type_a.id)
        expect(page).not_to have_css('.alert-danger')
      end

      within_window(second_window) do
        @active_app_type = @app_type_b
        expand_test_master
        expect_app_context(@app_type_b)
        expect(page).to have_css("a[data-panel-tab='#{PanelB}']")
        expect(page).not_to have_css("a[data-panel-tab='#{PanelA}']")
        open_app_panel(PanelB)
        expect(User.find(@user1.id).read_attribute(:app_type_id)).to eq(@app_type_a.id)
        expect(page).not_to have_css('.alert-danger')
      end

      expect(User.find(@user1.id).read_attribute(:app_type_id)).to eq(@app_type_a.id)
    ensure
      if second_window
        browser = page.driver.browser
        if browser.window_handles.include?(second_window.handle)
          browser.switch_to.window(second_window.handle)
          browser.close
        end
        browser.switch_to.window(original_window.handle) if browser.window_handles.include?(original_window.handle)
      end
    end
  end

  it 'shows the correct master panel tabs for each user when switching users within a session' do
    # User 1 sees PanelA but not PanelC
    login_as @user1, @user1_password
    expand_test_master
    expect(page).to have_css("a[data-panel-tab='#{PanelA}']", wait: 15)
    expect(page).not_to have_css("a[data-panel-tab='#{PanelC}']")
    logout

    # User 2 sees PanelC but not PanelA - templates must not leak between users
    login_as @user2, @user2_password
    expand_test_master
    expect(page).to have_css("a[data-panel-tab='#{PanelC}']", wait: 15)
    expect(page).not_to have_css("a[data-panel-tab='#{PanelA}']")
  end

  # Smoke test only (see top-of-file comment) - not a regression test for the global-row fix.
  it 'keeps template loading and master UI functional across repeated requests from multiple users' do
    login_as @user1, @user1_password
    expand_test_master
    expect(page.evaluate_script('_fpa.status.loaded_templates')).to be true
    expect_master_to_have_expanded(@master_id)
    logout

    login_as @user2, @user2_password
    expand_test_master
    expect(page.evaluate_script('_fpa.status.loaded_templates')).to be true
    expect_master_to_have_expanded(@master_id)
    logout

    login_as @user1, @user1_password
    expand_test_master
    expect(page.evaluate_script('_fpa.status.loaded_templates')).to be true
    expect_master_to_have_expanded(@master_id)
  end
end

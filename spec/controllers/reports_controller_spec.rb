# frozen_string_literal: true

# Purpose: Controller specs for ReportsController, covering report lookup, JSON output,
# authorization and ownership for direct report-table edits, and YAML-to-JSON persistence (issues #1651, #1663, #1675).

require 'rails_helper'

RSpec.describe ReportsController, type: :controller do
  render_views

  include ControllerMacros
  include ModelSupport
  include MasterSupport
  include ReportSupport

  before :example do
    create_admin
    create_user
    create_reports
    setup_report_access
  end

  before_each_login_user

  def setup_report_access
    first_rep = Report.active.searchable.first
    expect(first_rep).to be_a Report

    unless @user.can? :view_reports, :general
      Admin::UserAccessControl.create! app_type: @user.app_type, access: :read, resource_type: :general, resource_name: :view_reports, current_admin: @admin
    end

    unless @user.can? first_rep.name, :report
      Admin::UserAccessControl.create! app_type: @user.app_type, access: :read, resource_type: :report, resource_name: first_rep.name, current_admin: @admin
    end

    res = Report.active.searchable.for_user(@user)
    expect(res.length).to be >= 1
    expect(res.first).to eq first_rep
  end

  it 'gets a report by numeric or string ID' do
    @test_report = @report1
    setup_report_access

    get :show, params:  { id: @test_report.id }
    expect(response).to have_http_status 200
    expect(assigns(:report)).to eq(@test_report)

    get :show, params:  { id: "#{@test_report.item_type}__#{@test_report.short_name}" }
    expect(response).to have_http_status 200
    expect(assigns(:report)).to eq(@test_report)

    expect { get :show, params: { id: "#{@test_report.item_type}__#{@test_report.short_name}1" } }.to raise_error(ActiveRecord::RecordNotFound)

    get :show, params:  { id: @test_report.item_type.to_s }
    expect(response).to have_http_status 400
  end

  it 'does not echo the internal :ids_filter_previous binding in JSON search attributes' do
    @test_report = @report1
    setup_report_access

    get :show, params: { id: @test_report.id, format: :json, search_attrs: { _report_id_: '' } }
    expect(response).to have_http_status 200

    json = response.parsed_body
    expect(json).to have_key('results')
    expect(json['search_attributes']).not_to have_key('ids_filter_previous')
  end

  it 'requires a user session even when an admin session is present' do
    sign_out @user
    @request.env['devise.mapping'] = Devise.mappings[:admin]
    sign_in @admin

    get :index

    expect(response).to redirect_to(new_user_session_path)
    expect(assigns(:reports)).to be_nil
  end

  it 'continues to evaluate the admin session while a matching user is signed in' do
    @user.current_admin = @admin
    @user.update!(email: @admin.email)
    @request.env['devise.mapping'] = Devise.mappings[:admin]
    sign_in @admin
    expect(controller).to receive(:current_admin).at_least(:once).and_call_original

    get :index
    expect(response).to have_http_status(:ok)

    get :show, params: { id: @report1.id }
    expect(response).to have_http_status(:ok)
  end

  it 'passes only the current user to report list actions when an admin is also signed in' do
    @request.env['devise.mapping'] = Devise.mappings[:admin]
    sign_in @admin
    expect(controller).to receive(:current_admin).at_least(:once).and_call_original
    list = instance_double(
      Reports::ReportList,
      add_items_to_list: 1,
      update_items_in_list: 1,
      remove_items_from_list: [1]
    )
    params = { list_name: 'test_list', items: ['{}'] }

    expect(Reports::ReportList).to receive(:setup)
      .with('test_list', ['{}'], @user).exactly(3).times.and_return(list)

    post :add_to_list, params: { id: @report1.id, add_to_list: params }
    post :update_list, params: { id: @report1.id, update_list: params }
    post :remove_from_list, params: { id: @report1.id, remove_from_list: params }

    expect(response).to have_http_status(:ok)
  end

  describe 'directly editing report table data' do
    before(:all) do
      ActiveRecord::Base.connection.execute <<~SQL.squish
        DROP TABLE IF EXISTS dynamic_test.report_ownerless_issue_1651;
        CREATE TABLE dynamic_test.report_ownerless_issue_1651 (
          id serial PRIMARY KEY,
          label varchar
        );
        INSERT INTO dynamic_test.report_ownerless_issue_1651 (label) VALUES ('original');
        DROP TABLE IF EXISTS dynamic_test.report_plain_user_issue_1651;
        CREATE TABLE dynamic_test.report_plain_user_issue_1651 (
          id serial PRIMARY KEY,
          label varchar,
          user_id integer
        );
        DROP TABLE IF EXISTS dynamic_test.report_raw_admin_issue_1651;
        CREATE TABLE dynamic_test.report_raw_admin_issue_1651 (
          id serial PRIMARY KEY,
          label varchar,
          admin_id integer
        );
        INSERT INTO dynamic_test.report_raw_admin_issue_1651 (label) VALUES ('original');
        DROP TABLE IF EXISTS dynamic_test.report_multi_editable_issue;
        CREATE TABLE dynamic_test.report_multi_editable_issue (
          id serial PRIMARY KEY,
          multi_editable_list_items varchar[]
        );
        INSERT INTO dynamic_test.report_multi_editable_issue (multi_editable_list_items) VALUES ('{original}');
      SQL
    end

    after(:all) do
      ActiveRecord::Base.connection.execute 'DROP TABLE IF EXISTS dynamic_test.report_ownerless_issue_1651'
      ActiveRecord::Base.connection.execute 'DROP TABLE IF EXISTS dynamic_test.report_plain_user_issue_1651'
      ActiveRecord::Base.connection.execute 'DROP TABLE IF EXISTS dynamic_test.report_raw_admin_issue_1651'
      ActiveRecord::Base.connection.execute 'DROP TABLE IF EXISTS dynamic_test.report_multi_editable_issue'
    end

    def make_report_editable(table_name, field_names)
      @report1.update!(
        current_admin: @admin,
        edit_model: table_name,
        edit_field_names: field_names
      )
      @report1
    end

    def update_report_item(report, item, attributes)
      param_name = report.edit_model_class.to_s.ns_underscore.gsub('__', '_')
      put :update, params: { report_id: report.id, id: item.id, param_name => attributes }
    end

    def create_report_item(report, attributes)
      param_name = report.edit_model_class.to_s.ns_underscore.gsub('__', '_')
      post :create, params: { report_id: report.id, param_name => attributes }
    end

    def sign_in_as_admin(admin)
      @request.env['devise.mapping'] = Devise.mappings[:admin]
      sign_in admin
    end

    def grant_report_data_capabilities(*capabilities)
      capabilities.each do |capability|
        Admin::UserAccessControl.create!(
          app_type: @user.app_type,
          user: @user,
          access: :read,
          resource_type: :general,
          resource_name: capability,
          current_admin: @admin
        )
      end
    end

    it 'returns update validation errors as JSON with status 422, as for create' do
      item = Classification::GeneralSelection.create!(
        current_admin: @admin,
        item_type: "report_edit_issue_1675_#{SecureRandom.hex(4)}",
        name: 'Issue 1675 update selection',
        value: "issue_1675_#{SecureRandom.hex(4)}",
        position: 1
      )
      report = make_report_editable('general_selections', 'name,position')
      sign_in_as_admin(@admin)

      update_report_item(report, item, name: '')

      expect(response).to have_http_status(:unprocessable_entity)
      expect(response.parsed_body).to have_key('name')
      expect(item.reload.name).to eq 'Issue 1675 update selection'
    end

    it 'sets the acting admin when updating an admin-controlled table' do
      item = Classification::GeneralSelection.create!(
        current_admin: @admin,
        item_type: "report_edit_issue_1651_#{SecureRandom.hex(4)}",
        name: 'Issue 1651 selection',
        value: "issue_1651_#{SecureRandom.hex(4)}",
        position: 1
      )
      report = make_report_editable('general_selections', 'position')
      sign_in_as_admin(@admin)

      update_report_item(report, item, position: 2)

      expect(response).to have_http_status(:ok)
      expect(item.reload.position).to eq 2
      expect(item.admin_id).to eq @admin.id
    end

    it 'allows an admin with reports edit capability to update an admin-controlled table' do
      item = Classification::GeneralSelection.create!(
        current_admin: @admin,
        item_type: "report_edit_issue_1651_#{SecureRandom.hex(4)}",
        name: 'Issue 1651 capable selection',
        value: "issue_1651_#{SecureRandom.hex(4)}",
        position: 1
      )
      report = make_report_editable('general_selections', 'position')
      capable_admin, = ControllerMacros.create_admin(with_capabilities: ['reports_edit_admin_tables'])
      sign_in_as_admin(capable_admin)

      update_report_item(report, item, position: 2)

      expect(response).to have_http_status(:ok)
      expect(item.reload.position).to eq 2
      expect(item.admin_id).to eq capable_admin.id
    end

    it 'offers reports edit capability when administering admins' do
      expect(Admin::ManageAdminsController::ControllerList).to include('reports_edit_admin_tables')
    end

    it 'sets the acting admin when creating an admin-controlled table item' do
      report = make_report_editable('general_selections', 'item_type,name,value,position')
      sign_in_as_admin(@admin)
      expect_any_instance_of(Classification::GeneralSelection)
        .to receive(:current_admin=).with(@admin).and_call_original

      create_report_item(
        report,
        item_type: "report_edit_issue_1651_#{SecureRandom.hex(4)}",
        name: 'Issue 1651 created selection',
        value: "issue_1651_#{SecureRandom.hex(4)}",
        position: 1
      )

      expect(response).to have_http_status(:ok)
      expect(Classification::GeneralSelection.find(response.parsed_body.dig('report_item', 'id')).admin_id)
        .to eq @admin.id
    end

    it 'sets the acting admin when updating a model without an admin_id column' do
      other_admin, = ControllerMacros.create_admin
      report = make_report_editable('admins', 'first_name')
      sign_in_as_admin(@admin)
      expect_any_instance_of(Admin).to receive(:current_admin=).with(@admin).and_call_original

      update_report_item(report, other_admin, first_name: 'Updated Admin')

      expect(response).to have_http_status(:ok)
      expect(other_admin.reload.first_name).to eq 'Updated Admin'
    end

    it 'does not allow a user capability to bypass admin-controlled table authorization' do
      item = Classification::GeneralSelection.create!(
        current_admin: @admin,
        item_type: "report_edit_issue_1651_#{SecureRandom.hex(4)}",
        name: 'Issue 1651 user restriction',
        value: "issue_1651_#{SecureRandom.hex(4)}",
        position: 1
      )
      report = make_report_editable('general_selections', 'position')
      %i[edit_report_data create_report_data].each do |capability|
        Admin::UserAccessControl.create!(
          app_type: @user.app_type,
          user: @user,
          access: :read,
          resource_type: :general,
          resource_name: capability,
          current_admin: @admin
        )
      end

      update_report_item(report, item, position: 2)

      expect(response).to have_http_status(:unauthorized)
      expect(item.reload.position).to eq 1
    end

    it 'requires access to the report for user edit and create endpoints' do
      inaccessible_report = @report1.dup
      inaccessible_report.current_admin = @admin
      inaccessible_report.name = "Inaccessible Report #{SecureRandom.hex(4)}"
      inaccessible_report.short_name = "inaccessible_report_#{SecureRandom.hex(4)}"
      inaccessible_report.edit_model = 'report_ownerless_issue_1651'
      inaccessible_report.edit_field_names = 'label'
      inaccessible_report.save!

      %i[edit_report_data create_report_data].each do |capability|
        Admin::UserAccessControl.create!(
          app_type: @user.app_type,
          user: @user,
          access: :read,
          resource_type: :general,
          resource_name: capability,
          current_admin: @admin
        )
      end
      expect(@user.can?(:edit_report_data)).to be_truthy
      expect(@user.can?(:create_report_data)).to be_truthy
      allow_any_instance_of(Report).to receive(:can_access?).and_return(false)

      item = inaccessible_report.edit_model_class.find(1)
      param_name = inaccessible_report.edit_model_class.to_s.ns_underscore.gsub('__', '_')

      get :edit, params: { report_id: inaccessible_report.id, id: item.id }
      expect(response).to have_http_status(:unauthorized)
      get :edit, params: { report_id: inaccessible_report.id, id: 99_999_999 }
      expect(response).to have_http_status(:unauthorized)

      put :update, params: {
        report_id: inaccessible_report.id, id: item.id, param_name => { label: 'updated' }
      }
      expect(response).to have_http_status(:unauthorized)

      get :new, params: { report_id: inaccessible_report.id }
      expect(response).to have_http_status(:unauthorized)

      post :create, params: {
        report_id: inaccessible_report.id, param_name => { label: 'created' }
      }
      expect(response).to have_http_status(:unauthorized)
    end

    it 'saves an array submitted for a multi editable list field as an array' do
      report = make_report_editable('report_multi_editable_issue', 'multi_editable_list_items')
      grant_report_data_capabilities(:edit_report_data)
      item = report.edit_model_class.last

      update_report_item(report, item, multi_editable_list_items: %w[one two])

      expect(response).to have_http_status(:ok)
      expect(item.reload.multi_editable_list_items).to eq %w[one two]
    end

    it 'saves text submitted for a multi editable list field as one item per line' do
      report = make_report_editable('report_multi_editable_issue', 'multi_editable_list_items')
      grant_report_data_capabilities(:edit_report_data)
      item = report.edit_model_class.last

      update_report_item(report, item, multi_editable_list_items: "one\r\ntwo\r\n")

      expect(response).to have_http_status(:ok)
      expect(item.reload.multi_editable_list_items).to eq %w[one two]
    end

    it 'allows a user to create and update a normal table and does not force save' do
      UserPreference.where(user: @user).delete_all
      report = make_report_editable('user_preferences', 'date_format')
      grant_report_data_capabilities(:edit_report_data, :create_report_data)
      expect_any_instance_of(UserPreference).not_to receive(:force_save!)

      create_report_item(report, date_format: UserPreferencesHelper::DateFormats.keys.first)
      expect(response).to have_http_status(:ok)
      item = UserPreference.find(response.parsed_body.dig('report_item', 'id'))

      new_format = UserPreferencesHelper::DateFormats.keys.find { |format| format != item.date_format }
      update_report_item(report, item, date_format: new_format)

      expect(response).to have_http_status(:ok)
      expect(item.reload.date_format).to eq new_format
      expect(item.user_id).to eq @user.id
    end

    it 'does not allow a restricted admin to update an admin-controlled table' do
      item = Classification::GeneralSelection.create!(
        current_admin: @admin,
        item_type: "report_edit_issue_1651_#{SecureRandom.hex(4)}",
        name: 'Issue 1651 restricted selection',
        value: "issue_1651_#{SecureRandom.hex(4)}",
        position: 1
      )
      report = make_report_editable('general_selections', 'position')
      limited_admin, = ControllerMacros.create_admin(with_capabilities: ['general_selections'])
      sign_in_as_admin(limited_admin)

      get :edit, params: { report_id: report.id, id: item.id }
      expect(response).to have_http_status(:unauthorized)

      update_report_item(report, item, position: 2)

      expect(response).to have_http_status(:unauthorized)
      expect(item.reload.position).to eq 1
    end

    it 'uses the logged-in user to create a user-owned item for a restricted admin' do
      UserPreference.where(user: @user).delete_all
      report = make_report_editable('user_preferences', 'date_format')
      limited_admin, = ControllerMacros.create_admin(with_capabilities: ['user_preferences'])
      sign_in_as_admin(limited_admin)
      expect_any_instance_of(UserPreference).to receive(:force_save!).and_call_original
      expect(Admin::UserActionLog).to receive(:create!).with(hash_including(user_id: @user.id)).and_call_original

      create_report_item(report, date_format: UserPreferencesHelper::DateFormats.keys.first)

      expect(response).to have_http_status(:ok)
      item = UserPreference.find(response.parsed_body.dig('report_item', 'id'))
      expect(item.user_id).to eq @user.id
    end

    it 'uses the logged-in user for action logging without changing ownership on update' do
      other_user, = ControllerMacros.create_user
      item = other_user.user_preference || UserPreference.create!(current_user: other_user)
      report = make_report_editable('user_preferences', 'date_format')
      limited_admin, = ControllerMacros.create_admin(with_capabilities: ['user_preferences'])
      sign_in_as_admin(limited_admin)
      expect_any_instance_of(UserPreference).to receive(:force_save!).and_call_original
      expect(Admin::UserActionLog).to receive(:create!).with(hash_including(user_id: @user.id)).and_call_original
      date_format = UserPreferencesHelper::DateFormats.keys.find { |format| format != item.date_format }

      update_report_item(report, item, date_format:)

      expect(response).to have_http_status(:ok)
      expect(item.reload.user_id).to eq other_user.id
      expect(item.date_format).to eq date_format
    end

    it 'preserves a blank user_id when an unrestricted admin updates an admin table' do
      item = Admin::UserAccessControl.create!(
        current_admin: @admin,
        app_type: @user.app_type,
        access: :read,
        resource_type: :table,
        resource_name: :player_infos,
        role_name: "issue_1651_#{SecureRandom.hex(4)}",
        user: nil
      )
      report = make_report_editable('user_access_controls', 'access')
      sign_in_as_admin(@admin)

      update_report_item(report, item, access: 'create')

      expect(response).to have_http_status(:ok)
      expect(item.reload.user_id).to be_nil
      expect(item.access).to eq 'create'
    end

    it 'does not change an optional admin model user_id on update' do
      other_user, = ControllerMacros.create_user
      item = Classification::College.create!(
        current_user: other_user,
        name: "Issue 1651 original #{SecureRandom.hex(4)}"
      )
      report = make_report_editable('colleges', 'disabled')
      sign_in_as_admin(@admin)

      update_report_item(report, item, disabled: true)

      expect(response).to have_http_status(:ok)
      expect(item.reload.user_id).to eq other_user.id
      expect(item).to be_disabled
    end

    it 'allows a restricted admin to create an optional user-backed admin model' do
      model_class = Classification::College
      report = make_report_editable('colleges', 'name')
      limited_admin, = ControllerMacros.create_admin(with_capabilities: ['colleges'])
      sign_in_as_admin(limited_admin)

      create_report_item(report, name: "Issue 1651 #{SecureRandom.hex(4)}")

      expect(response).to have_http_status(:ok)
      expect(model_class.find(response.parsed_body.dig('report_item', 'id')).user_id).to eq @user.id
    end

    it 'blocks a restricted admin from creating the Admin model' do
      report = make_report_editable('admins', 'email')
      limited_admin, = ControllerMacros.create_admin(with_capabilities: ['admins'])
      sign_in_as_admin(limited_admin)

      expect(controller).not_to receive(:set_instance_from_build)

      create_report_item(report, email: "blocked-#{SecureRandom.hex(4)}@example.com")

      expect(response).to have_http_status(:unauthorized)
    end

    it 'resolves the configured edit model without trusting an unrelated table_name parameter' do
      report = make_report_editable('{{table_name}}', '{{table_fields}}')

      expect(report.edit_model_requires_admin?).to be false
      expect(report.edit_model_requires_admin?(table_name: 'general_selections')).to be true
      expect(report.edit_model_requires_admin?(table_name: 'report_ownerless_issue_1651')).to be false

      report.update!(edit_model: 'general_selections', edit_field_names: 'position', current_admin: @admin)
      expect(report.edit_model_requires_admin?(table_name: nil)).to be true
      expect(report.edit_model_requires_admin?(table_name: 'report_ownerless_issue_1651')).to be true
    end

    it 'does not bypass admin model authorization with table-name capitalization' do
      report = make_report_editable('{{table_name}}', '{{table_fields}}')
      limited_admin, = ControllerMacros.create_admin(with_capabilities: ['admins'])
      sign_in_as_admin(limited_admin)

      post :create, params: {
        report_id: report.id,
        table_name: 'Admins',
        admin: { email: "blocked-#{SecureRandom.hex(4)}@example.com" }
      }

      expect(response).to have_http_status(:unauthorized)
    end

    it 'requires an unrestricted admin for an unregistered table with an admin_id column' do
      report = make_report_editable('report_raw_admin_issue_1651', 'label')
      limited_admin, = ControllerMacros.create_admin(with_capabilities: ['reference_data'])
      sign_in_as_admin(limited_admin)
      item = report.edit_model_class.find(1)

      update_report_item(report, item, label: 'blocked')

      expect(response).to have_http_status(:unauthorized)
      expect(item.reload.label).to eq 'original'
    end

    it 'stamps the acting admin on an unregistered table with an admin_id column' do
      report = make_report_editable('report_raw_admin_issue_1651', 'label')
      sign_in_as_admin(@admin)
      item = report.edit_model_class.find(1)

      update_report_item(report, item, label: 'updated')

      expect(response).to have_http_status(:ok)
      expect(item.reload.admin_id).to eq @admin.id
      expect(item.label).to eq 'updated'
    end

    it 'assigns the logged-in user to a new raw user-owned table record' do
      report = make_report_editable('report_plain_user_issue_1651', 'label,user_id')
      model_class = report.edit_model_class
      allow(Resources::Models).to receive(:find_by).and_call_original
      allow(Resources::Models).to receive(:find_by)
        .with(table_name: 'report_plain_user_issue_1651')
        .and_return(model: model_class)
      limited_admin, = ControllerMacros.create_admin(with_capabilities: ['reference_data'])
      sign_in_as_admin(limited_admin)

      create_report_item(report, label: 'created', user_id: 1)

      expect(response).to have_http_status(:ok)
      expect(model_class.find_by(label: 'created').user_id).to eq @user.id
    end

    it 'attributes an update to a raw report table record to the logged-in user' do
      report = make_report_editable('report_plain_user_issue_1651', 'label,user_id')
      model_class = report.edit_model_class
      other_user, = ControllerMacros.create_user
      item = model_class.create!(label: 'original', user_id: other_user.id)
      allow(Resources::Models).to receive(:find_by).and_call_original
      allow(Resources::Models).to receive(:find_by)
        .with(table_name: 'report_plain_user_issue_1651')
        .and_return(model: model_class)
      Admin::UserAccessControl.create!(
        app_type: @user.app_type,
        user: @user,
        access: :read,
        resource_type: :general,
        resource_name: :edit_report_data,
        current_admin: @admin
      )

      update_report_item(report, item, label: 'updated')

      expect(response).to have_http_status(:ok)
      expect(item.reload.user_id).to eq @user.id
    end

    it 'resolves known admin models without relying on the resource registry cache' do
      report = make_report_editable('user_roles', 'role_name')
      allow(Resources::Models).to receive(:find_by).and_return(nil)

      expect(report.edit_model_class).to eq Admin::UserRole
      expect(report.edit_model_requires_admin?).to be true

      {
        'admin_action_logs' => Admin::AdminActionLog,
        'datadic_choices' => Datadic::Choice,
        'imports_model_generators' => Imports::ModelGenerator,
        'nfs_store_filters' => NfsStore::Filter::Filter,
        'redcap_data_dictionaries' => Redcap::DataDictionary
      }.each do |table_name, model_class|
        model_report = Report.new(edit_model: table_name)
        expect(model_report.edit_model_class).to eq model_class
        expect(model_report.edit_model_requires_admin?).to be true
      end
    end

    it 'renders and authorizes report edits for a plain audit model' do
      item = Admin::AdminActionLog.first
      item ||= Admin::AdminActionLog.create!(
        admin_id: @admin.id,
        item_id: @admin.id,
        item_type: 'admin',
        action: 'create',
        url: '/admin/admins',
        new_value: '{}'
      )
      report = make_report_editable('admin_action_logs', 'url,action,item_type')
      sign_in_as_admin(@admin)
      allow(Reports::Runner).to receive(:cached_fields).and_return(%i[id url action item_type])

      get :edit, params: { report_id: report.id, id: item.id }

      expect(response).to have_http_status(:ok)
      expect(response.body).to include('admin_admin_action_log[url]')
      expect(response.body).to include('admin_admin_action_log[action]')
      expect(response.body).to include('admin_admin_action_log[item_type]')
      expect(response.body).to include('data-codemirror-js="/assets/codemirror_sql')
      expect(response.body).to include('data-codemirror-css="/assets/codemirror_sql')

      put :update, params: {
        report_id: report.id,
        id: item.id,
        admin_admin_action_log: { url: '/updated-admin-action' }
      }

      expect(response).to have_http_status(:ok)
      expect(item.reload.url).to eq '/updated-admin-action'
    end

    it 'converts YAML for an editable JSON field and leaves a JSON field outside the report edit fields unchanged' do
      item = Admin::AdminActionLog.create!(
        admin_id: @admin.id,
        item_id: @admin.id,
        item_type: 'admin',
        action: 'update',
        url: '/admin/admins',
        prev_value: { 'status' => 'original' },
        new_value: { 'status' => 'before' }
      )
      report = make_report_editable('admin_action_logs', 'url,new_value')
      sign_in_as_admin(@admin)

      update_report_item(
        report,
        item,
        url: '/updated-admin-action',
        new_value: "name: Updated\nenabled: true\n",
        prev_value: "status: injected\n"
      )

      expect(response).to have_http_status(:ok)
      item.reload
      expect(item.new_value).to eq('name' => 'Updated', 'enabled' => true)
      expect(item.prev_value).to eq('status' => 'original')
    end

    it 'renders edited JSON fields as YAML cell HTML only when the option is enabled' do
      item = Admin::AdminActionLog.create!(
        admin_id: @admin.id,
        item_id: @admin.id,
        item_type: 'admin',
        action: 'update',
        url: '/admin/admins',
        prev_value: { 'status' => 'original' },
        new_value: { 'status' => 'before' }
      )
      report = make_report_editable('admin_action_logs', 'new_value')
      sign_in_as_admin(@admin)

      update_report_item(report, item, new_value: "status: after\n")
      expect(response.parsed_body['cell_html']).to eq({})

      report.options = <<~YAML
        view_options:
          show_all_json_as_yaml: true
        column_options:
          show_as:
            new_value: fixed-pre
      YAML
      report.save!
      update_report_item(report, item, new_value: "status: final\n")

      cell_html = response.parsed_body['cell_html']
      expect(cell_html.keys).to eq(['prev_value'])
      expect(cell_html['prev_value']).to include('class="report-yaml__editor"', 'status: original')
    end

    it 'renders edited boolean fields as checkbox cell HTML only when the option is enabled' do
      item = Classification::College.create!(
        current_user: @user,
        name: "Issue 1669 original #{SecureRandom.hex(4)}"
      )
      report = make_report_editable('colleges', 'disabled')
      sign_in_as_admin(@admin)

      update_report_item(report, item, disabled: true)
      expect(response.parsed_body['cell_html']).not_to have_key('disabled')

      report.options = "view_options:\n  show_all_booleans_as_checkboxed: true"
      report.save!
      update_report_item(report, item, disabled: true)

      expect(response.parsed_body.dig('cell_html', 'disabled')).to include('report-val-checked')
    end

    it 'saves a create posted without report params, as it did before YAML translation was added' do
      report = make_report_editable('admin_action_logs', 'url,new_value')
      sign_in_as_admin(@admin)
      allow_any_instance_of(Admin::AdminActionLog).to receive(:save).and_return(true)

      post :create, params: { report_id: report.id }

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body).to have_key('report_item')
    end

    it 'returns create validation errors as JSON with status 422, as for update' do
      report = make_report_editable('general_selections', 'item_type,name,value,position')
      sign_in_as_admin(@admin)

      create_report_item(
        report,
        item_type: "report_edit_issue_1675_#{SecureRandom.hex(4)}",
        name: '',
        value: "issue_1675_#{SecureRandom.hex(4)}",
        position: 1
      )

      expect(response).to have_http_status(:unprocessable_entity)
      expect(response.parsed_body).to have_key('name')
    end

    it 'returns a YAML parse error for the edited field as 422 JSON and does not save the item' do
      item = Admin::AdminActionLog.create!(
        admin_id: @admin.id,
        item_id: @admin.id,
        item_type: 'admin',
        action: 'update',
        url: '/admin/admins',
        prev_value: { 'status' => 'original' },
        new_value: { 'status' => 'before' }
      )
      report = make_report_editable('admin_action_logs', 'url,action,item_type,new_value')
      sign_in_as_admin(@admin)

      update_report_item(report, item, url: '/admin/changed', new_value: 'sadkfjhasdkfjkhj:{}asdfkjhsdf')

      expect(response).to have_http_status(:unprocessable_entity)
      expect(response.parsed_body).to have_key('new_value')
      expect(item.reload.url).to eq '/admin/admins'
      expect(item.new_value).to eq('status' => 'before')
    end

    it 'returns a YAML parse error for the edited field as 422 JSON and does not create the item' do
      report = make_report_editable('admin_action_logs', 'item_id,item_type,action,url,new_value')
      sign_in_as_admin(@admin)
      count = Admin::AdminActionLog.count

      create_report_item(
        report,
        item_id: @admin.id,
        item_type: 'admin',
        action: 'create',
        url: '/admin/created',
        new_value: 'sadkfjhasdkfjkhj:{}asdfkjhsdf'
      )

      expect(response).to have_http_status(:unprocessable_entity)
      expect(response.parsed_body).to have_key('new_value')
      expect(Admin::AdminActionLog.count).to eq count
    end

    it 'converts submitted YAML to JSON when creating a plain audit model' do
      report = make_report_editable(
        'admin_action_logs',
        'item_id,item_type,action,url,new_value'
      )
      sign_in_as_admin(@admin)

      create_report_item(
        report,
        item_id: @admin.id,
        item_type: 'admin',
        action: 'create',
        url: '/admin/admins',
        new_value: "roles:\n  - reviewer\n  - editor\n"
      )

      expect(response).to have_http_status(:ok)
      item = Admin::AdminActionLog.find(response.parsed_body.dig('report_item', 'id'))
      expect(item.new_value).to eq('roles' => %w[reviewer editor])
    end

    it 'refreshes the definition for a cached raw report model' do
      first_report = make_report_editable('report_ownerless_issue_1651', 'label')
      second_report = Report.new(edit_model: 'report_ownerless_issue_1651', edit_field_names: 'label')

      first_model = first_report.edit_model_class
      second_model = second_report.edit_model_class

      expect(second_model).not_to eq first_model
      expect(first_model.definition).to eq first_report
      expect(second_model.definition).to eq second_report
    end

    it 'does not reuse a singularized raw report class for another table' do
      plural_model = Report.new(edit_model: 'zz_statuses').edit_model_class
      singular_model = Report.new(edit_model: 'zz_status').edit_model_class

      expect(singular_model).not_to eq plural_model
      expect(plural_model.table_name).to eq 'zz_statuses'
      expect(singular_model.table_name).to eq 'zz_status'
    end

    it 'does not replace existing constants with raw report models' do
      original_class = Report::BadSearchCriteria
      raw_model = Report.new(edit_model: 'bad_search_criterias').edit_model_class

      expect(raw_model.to_s).to eq 'Report::BadSearchCriteria'
      expect(Report::BadSearchCriteria).to equal original_class
    end

    it 'allows an admin restricted by capabilities to update an ownerless table' do
      report = make_report_editable('report_ownerless_issue_1651', 'label')
      model_class = report.edit_model_class
      item = model_class.find(1)
      allow(Resources::Models).to receive(:find_by).and_call_original
      allow(Resources::Models).to receive(:find_by)
        .with(table_name: 'report_ownerless_issue_1651')
        .and_return(model: model_class)
      limited_admin, = ControllerMacros.create_admin(with_capabilities: ['general_selections'])
      sign_in_as_admin(limited_admin)

      update_report_item(report, item, label: 'updated')

      expect(response).to have_http_status(:ok)
      expect(item.reload.label).to eq 'updated'
    end

    it 'allows an admin restricted by capabilities to create an ownerless table item' do
      report = make_report_editable('report_ownerless_issue_1651', 'label')
      model_class = report.edit_model_class
      allow(Resources::Models).to receive(:find_by).and_call_original
      allow(Resources::Models).to receive(:find_by)
        .with(table_name: 'report_ownerless_issue_1651')
        .and_return(model: model_class)
      limited_admin, = ControllerMacros.create_admin(with_capabilities: ['general_selections'])
      sign_in_as_admin(limited_admin)

      create_report_item(report, label: 'created')

      expect(response).to have_http_status(:ok)
      expect(model_class.find_by(label: 'created')).to be_present
    end
  end
end

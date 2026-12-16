# frozen_string_literal: true

# Repro for issue #1663: editing a JSON/JSONB column from YAML text in an editable report over a standard
# ml_app table. Uses the built-in reference_data__table_data report (with the placeholder edit configuration
# {{table_name}} / {{table_fields}}) to edit admin_action_logs, which has no dynamic definition.
#
# Expected: YAML typed into the code editor is stored as a Hash in the json column.
# Actual (before the fix): the YAML text is stored as a JSON string.
#
# Also covers issue #1675: a create that fails validation shows the validation errors in a flash.

require 'rails_helper'

describe 'report edit of reference data table with YAML json field', js: true, driver: $browser_driver do
  include ModelSupport
  include AdminActionsSetup
  include FeatureSupport

  before(:all) do
    SetupHelper.feature_setup
    create_admin
    create_user
    ENV['FPHS_ADMIN_SETUP'] = 'yes'
    make_an_admin

    # Reports need a user session as well as the admin session that edits admin-controlled tables.
    # The same person is both, so give the user the admin's credentials.
    @original_user_email = @user.email
    @user.update_columns(email: @good_email)
    @user.update!(password: @good_password, password_confirmation: @good_password)
    @good_email = @user.email

    # Use the built-in Table Data report, changing only its edit configuration for this example.
    @report = Report.find_by(item_type: 'reference-data', short_name: 'table_data')
    raise 'reference_data table_data report is not present' unless @report

    @original_report_attrs = @report.attributes.slice('edit_model', 'edit_field_names')
    @report.update_columns(edit_model: '{{table_name}}', edit_field_names: '{{table_fields}}')
    expect(Report.find_by_id_or_resource_name('reference_data__table_data')).to eq @report

    %i[view_reports edit_report_data create_report_data].each do |capability|
      Admin::UserAccessControl.create!(app_type_id: @user.app_type_id, user: @user, current_admin: @admin,
                                       access: :read, resource_type: :general, resource_name: capability)
    end
    Admin::UserAccessControl.create!(app_type_id: @user.app_type_id, user: @user, current_admin: @admin,
                                     access: :read, resource_type: :report, resource_name: @report.alt_resource_name)

    @log = Admin::AdminActionLog.create!(
      admin_id: @admin.id,
      item_id: @admin.id,
      item_type: 'admin',
      action: 'update',
      url: '/admin/admins',
      prev_value: { 'status' => 'original' },
      new_value: { 'status' => 'before' }
    )
  end

  after(:all) do
    @report&.update_columns(@original_report_attrs)
    Admin::AdminActionLog.where(id: @log&.id).delete_all
    @user&.update_columns(email: @original_user_email) if @original_user_email
  end

  def report_url
    '/reports/reference_data__table_data?schema_name=ml_app&search_attrs%5Bno_run%5D=true&table_name=admin_action_logs'
  end

  def run_report
    login
    admin_sign_in_with_2fa
    visit report_url
    run_visited_report
  end

  # Run the report on the current page. The search button only sends a results request once the report criteria
  # JavaScript has attached its submit handlers (it marks them with report-auto-submit-tracked). Clicking before then
  # sends a full page request, so wait for the marker rather than for a fixed delay.
  def run_visited_report
    expect(page).to have_css('#report_query_form [type="submit"].report-auto-submit-tracked', wait: 10)
    within('#report_query_form') { find_button('table', wait: 10).click }
    expect(page).to have_css('.search-status-done', wait: 10)
    expect(page).to have_css("tr#report-item-#{@log.id}", wait: 10)
  end

  # Open the inline edit row for a result. The click is repeated only while the row has not opened: once it is in
  # edit mode the edit link is hidden, so clicking it again would not help.
  def open_edit_row(id)
    edit_row = "tr#report-item-edit-#{id}"
    3.times do
      find("tr#report-item-#{id} .edit-entity.glyphicon-pencil").click
      break if page.has_css?(edit_row, wait: 5)
    end
    expect(page).to have_css("#{edit_row} .CodeMirror", wait: 10)
  end

  def open_new_row
    3.times do
      find('#report-item-new .report-new-item-btn', wait: 10).click
      break if page.has_css?('tr.report-item-edit', wait: 5)
    end
    expect(page).to have_css('tr.report-item-edit .CodeMirror', wait: 10)
  end

  it 'saves YAML typed into the code editor as a Hash in the json column when updating a row' do
    run_report
    open_edit_row(@log.id)

    within("tr#report-item-edit-#{@log.id} td.report-el-edit-new_value") { find('.CodeMirror-code').click }
    page.send_keys(:control, 'a', :backspace)
    page.send_keys('name: Typed', :enter, 'enabled: true')

    find("tr#report-item-edit-#{@log.id} button.report-edit-submit").click
    expect(page).not_to have_css("tr#report-item-edit-#{@log.id}", wait: 10)

    stored = Admin::AdminActionLog.find(@log.id).new_value
    expect(stored).to eq('name' => 'Typed', 'enabled' => true)
  end

  it 'saves YAML typed into prev_value as a Hash in the json column when updating a row' do
    run_report
    open_edit_row(@log.id)

    within("tr#report-item-edit-#{@log.id} td.report-el-edit-prev_value") { find('.CodeMirror-code').click }
    page.send_keys(:control, 'a', :backspace)
    page.send_keys('status: Previous', :enter, 'enabled: true')

    find("tr#report-item-edit-#{@log.id} button.report-edit-submit").click
    expect(page).not_to have_css("tr#report-item-edit-#{@log.id}", wait: 10)

    expect(Admin::AdminActionLog.find(@log.id).prev_value).to eq('status' => 'Previous', 'enabled' => true)
  end

  it 'saves YAML typed into the code editor as a Hash in the json column when creating a row' do
    run_report

    before_ids = Admin::AdminActionLog.pluck(:id)
    find('#report-item-new .report-new-item-btn').click
    expect(page).to have_css('tr.report-item-edit .CodeMirror', wait: 10)

    within('tr.report-item-edit') do
      find("input[name*='[item_id]']").set(@admin.id.to_s)
      find("input[name*='[item_type]']").set('admin')
      find("input[name*='[action]']").set('create')
      find("input[name*='[url]']").set('/admin/created')
    end
    within('tr.report-item-edit td.report-el-edit-new_value') { find('.CodeMirror-code').click }
    page.send_keys('name: Created', :enter, 'enabled: true')

    find('tr.report-item-edit button.report-edit-submit').click
    expect(page).not_to have_css('tr.report-item-edit', wait: 10)

    created = Admin::AdminActionLog.where.not(id: before_ids).order(:id).last
    expect(created).to be_present
    expect(created.new_value).to eq('name' => 'Created', 'enabled' => true)
  end

  it 'shows create validation errors in a flash and keeps the new row open when a required field is blank' do
    run_report

    before_ids = Admin::AdminActionLog.pluck(:id)
    open_new_row

    find('tr.report-item-edit button.report-edit-submit').click

    expect(page).to have_css('.alert-warning', text: 'Form has errors. Check the highlighted fields.', wait: 10)
    expect(page).to have_css('tr.report-item-edit td.has-error .error-for-new_value', text: "can't be blank")
    expect(page).to have_css('tr.report-item-edit')
    expect(page).not_to have_content('Results are out of date')
    expect(Admin::AdminActionLog.where.not(id: before_ids)).to be_empty
  end

  it 'highlights the update validation error and keeps the row open when a required field is blank' do
    run_report
    open_edit_row(@log.id)

    within("tr#report-item-edit-#{@log.id} td.report-el-edit-new_value") { find('.CodeMirror-code').click }
    page.send_keys(:control, 'a', :backspace)

    find("tr#report-item-edit-#{@log.id} button.report-edit-submit").click

    expect(page).to have_css('.alert-warning', text: 'Form has errors. Check the highlighted fields.', wait: 10)
    expect(page).to have_css("tr#report-item-edit-#{@log.id} td.has-error .error-for-new_value", text: "can't be blank")
    expect(page).to have_css("tr#report-item-edit-#{@log.id}")
    expect(Admin::AdminActionLog.find(@log.id).new_value).to eq('status' => 'before')
  end

  it 'highlights the YAML field that cannot be parsed and keeps the row open with the entered text' do
    run_report
    open_edit_row(@log.id)

    within("tr#report-item-edit-#{@log.id} td.report-el-edit-new_value") { find('.CodeMirror-code').click }
    page.send_keys(:control, 'a', :backspace)
    page.send_keys('sadkfjhasdkfjkhj:{}asdfkjhsdf')

    find("tr#report-item-edit-#{@log.id} button.report-edit-submit").click

    expect(page).to have_css("tr#report-item-edit-#{@log.id} td.has-error .error-for-new_value", text: 'must be valid YAML', wait: 10)
    expect(page).to have_css("tr#report-item-edit-#{@log.id} .CodeMirror-code", text: 'sadkfjhasdkfjkhj:{}asdfkjhsdf')
    expect(Admin::AdminActionLog.find(@log.id).new_value).to eq('status' => 'before')
  end

  it 'highlights the YAML field that cannot be parsed when creating a row and keeps the row open' do
    run_report

    before_ids = Admin::AdminActionLog.pluck(:id)
    open_new_row

    within('tr.report-item-edit') do
      find("input[name*='[item_id]']").set(@admin.id.to_s)
      find("input[name*='[item_type]']").set('admin')
      find("input[name*='[action]']").set('create')
      find("input[name*='[url]']").set('/admin/created')
    end
    within('tr.report-item-edit td.report-el-edit-new_value') { find('.CodeMirror-code').click }
    page.send_keys('sadkfjhasdkfjkhj:{}asdfkjhsdf')

    find('tr.report-item-edit button.report-edit-submit').click

    expect(page).to have_css('tr.report-item-edit td.has-error .error-for-new_value', text: 'must be valid YAML', wait: 10)
    expect(page).to have_css('tr.report-item-edit .CodeMirror-code', text: 'sadkfjhasdkfjkhj:{}asdfkjhsdf')
    expect(Admin::AdminActionLog.where.not(id: before_ids)).to be_empty
  end

  it 'shows a YAML list containing markup as escaped YAML text in the row, not as HTML' do
    run_report
    open_edit_row(@log.id)

    within("tr#report-item-edit-#{@log.id} td.report-el-edit-new_value") { find('.CodeMirror-code').click }
    page.send_keys(:control, 'a', :backspace)
    page.send_keys("- '<b>bold</b>'", :enter, '- plain', :enter)

    find("tr#report-item-edit-#{@log.id} button.report-edit-submit").click
    expect(page).not_to have_css("tr#report-item-edit-#{@log.id}", wait: 10)

    row_cell = find("tr#report-item-#{@log.id} td[data-col-type='new_value']")
    expect(row_cell).not_to have_css('b')
    row_cell.find('.report-yaml__caret').click
    expect(row_cell).to have_css('.CodeMirror-line', text: '<b>bold</b>', wait: 10)
    expect(row_cell).to have_css('.CodeMirror-line', text: '- plain')
  end

  it 'shows the saved YAML value in the row after an edit, matching the rerun' do
    run_report
    open_edit_row(@log.id)

    within("tr#report-item-edit-#{@log.id} td.report-el-edit-new_value") { find('.CodeMirror-code').click }
    page.send_keys(:control, 'a', :backspace)
    page.send_keys('id: 42', :enter, 'name: Edited', :enter)

    find("tr#report-item-edit-#{@log.id} button.report-edit-submit").click
    expect(page).not_to have_css("tr#report-item-edit-#{@log.id}", wait: 10)

    stored = Admin::AdminActionLog.find(@log.id).new_value
    expect(stored).to eq('id' => 42, 'name' => 'Edited')
    expect(saved_yaml_value("tr#report-item-#{@log.id} td[data-col-type='new_value']")).to eq(stored)

    visit report_url
    run_visited_report
    expect(saved_yaml_value("tr#report-item-#{@log.id} td[data-col-type='new_value']")).to eq(stored)
  end

  # The value shown in a report's YAML cell, read from its editor, which is inside a section that may be collapsed
  def saved_yaml_value(cell_selector)
    YAML.safe_load(find("#{cell_selector} textarea.report-yaml__editor", visible: :all).value)
  end
end

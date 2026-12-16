# frozen_string_literal: true

# End-to-end coverage of a dynamic model with the reported config (json_doc, multi_editable_choices and
# multi_editable_list) in the reference data Table Data report: creating, opening and updating rows, from the
# configuration through the submitted data, the stored values and the values shown in the UI again.

require 'rails_helper'

describe 'report rows for a dynamic model with json and multi editable fields', js: true, driver: $browser_driver do
  include ModelSupport
  include AdminActionsSetup
  include FeatureSupport
  include TestFieldsDmSupport
  include MasterSupport

  let(:table_name) { 'test_json_and_multi_choice_fields' }
  let(:choices_field) { 'dynamic_model_test_json_and_multi_choice_field[multi_editable_choices]' }
  let(:list_field) { 'dynamic_model_test_json_and_multi_choice_field[multi_editable_list]' }

  let(:dm_options) do
    <<~YAML
      _db_columns:
        id:
          type: integer
        json_doc:
          type: jsonb
        multi_editable_choices:
          type: string
          array: true
        multi_editable_list:
          type: string
          array: true
        note_text:
          type: string
        master_id:
          type: integer
        user_id:
          type: integer
        created_at:
          type: datetime
        updated_at:
          type: datetime


      _comments:
        table: 'Dynamicmodel: Test Json And Multi Choice Fields'
        fields:
          multi_editable_choices: Choices
          multi_editable_list: List


      _configurations:
        use_current_version: true
      default:

        labels:
          multi_editable_choices: Choices
          multi_editable_list: List

        field_options:

          multi_editable_choices:
            edit_as:
              field_type: multi_editable_choices_test

          multi_editable_list:
            edit_as:
              field_type: multi_editable_list_test
    YAML
  end

  before(:all) do
    SetupHelper.feature_setup
    create_admin
    create_user
    ENV['FPHS_ADMIN_SETUP'] = 'yes'
    make_an_admin

    # Reports need a user session as well as the admin session that edits admin-controlled tables.
    @original_user_email = @user.email
    @user.update_columns(email: @good_email)
    @user.update!(password: @good_password, password_confirmation: @good_password)
    @good_email = @user.email

    @report = Report.find_by(item_type: 'reference-data', short_name: 'table_data')
    raise 'reference_data table_data report is not present' unless @report

    @original_report_attrs = @report.attributes.slice('edit_model', 'edit_field_names')
    @report.update_columns(edit_model: '{{table_name}}', edit_field_names: '{{table_fields}}')

    %i[view_reports edit_report_data create_report_data].each do |capability|
      Admin::UserAccessControl.create!(app_type_id: @user.app_type_id, user: @user, current_admin: @admin,
                                       access: :read, resource_type: :general, resource_name: capability)
    end
  end

  after(:all) do
    @report&.update_columns(@original_report_attrs)
    @user&.update_columns(email: @original_user_email) if @original_user_email
  end

  before do
    change_setting('AllowDynamicMigrations', true)
    create_master
    dm = DynamicModel.create! current_admin: @admin,
                              name: 'Test Json And Multi Choice Fields',
                              schema_name: 'dynamic_test',
                              table_name: table_name,
                              category: :details,
                              options: dm_options,
                              field_list: 'json_doc multi_editable_choices multi_editable_list note_text',
                              primary_key_name: 'id',
                              foreign_key_name: 'master_id',
                              position: 11
    dm.current_admin = @admin
    dm.update_tracker_events
    setup_access :"dynamic_model__#{table_name}", user: @user
  end

  after do
    DynamicModel.active.where(table_name: table_name).reload.each { |dm| dm.disable!(@admin) }
    change_setting('AllowDynamicMigrations', false)
  end

  def open_report_table
    login
    admin_sign_in_with_2fa
    visit "/reports/reference_data__table_data?schema_name=dynamic_test&search_attrs%5Bno_run%5D=true&table_name=#{table_name}"
    finish_page_loading
    # The seeded report has auto_submit_on_load, so it runs itself. Clicking the table button as well races with
    # that run and the re-rendering of the form, so wait for the auto run to finish instead.
    expect(page).to have_css('.search-status-done', wait: 10)
    wait_for_ui_to_settle
    scroll_to('#report-item-new .report-new-item-btn')
  end

  def click_add
    scroll_to('#report-item-new .report-new-item-btn')
    find('#report-item-new .report-new-item-btn').click
    expect(page).to have_css('tr.report-item-edit .CodeMirror', wait: 15)
    find("tr.report-item-edit input[name*='[master_id]']", visible: :all).set(@master.id.to_s)
  end

  def open_saved_row_for_edit(item)
    wait_for_ui_to_settle
    scroll_to("tr#report-item-#{item.id} .edit-entity.glyphicon-pencil")
    find("tr#report-item-#{item.id} .edit-entity.glyphicon-pencil").click
    expect(page).to have_css('tr.report-item-edit .CodeMirror', wait: 15)
  end

  def type_into_editor(cell_class, text)
    within("tr.report-item-edit td.report-el-edit-#{cell_class}") { find('.CodeMirror-code').click }
    send_editor_text(text)
  end

  # CodeMirror inserts its wrapper straight after the textarea it replaces, so find the editor from the textarea
  def type_into_form_editor(form, field, text)
    textarea = find("#{form} textarea[name*='[#{field}]']", visible: :all)
    editor = textarea.find(:xpath, "following-sibling::div[contains(@class, 'CodeMirror')][1]")
    editor.find('.CodeMirror-code').click
    send_editor_text(text)
  end

  def send_editor_text(text)
    page.send_keys(:control, 'a', :backspace)
    keys = text.split("\n").each_with_index.flat_map { |line, i| i.zero? ? [line] : [:enter, line] }
    page.send_keys(*keys)
  end

  def expect_code_editor_lines(cell_class, lines)
    lines.each do |line|
      selector = "tr.report-item-edit td.report-el-edit-#{cell_class} .CodeMirror-line"
      expect(page).to have_css(selector, text: line, wait: 10)
    end
  end

  def submit_edit_row
    find('tr.report-item-edit button.report-edit-submit').click
    expect(page).to have_no_css('tr.report-item-edit', wait: 10)
  end

  def saved_item
    DynamicModel::TestJsonAndMultiChoiceField.last
  end

  # Stores a row through the model, in the same formats the report edit form saves.
  def create_saved_row(json:, choices:, list:)
    item = DynamicModel::TestJsonAndMultiChoiceField.new(master: @master, current_user: @user)
    item.assign_attributes(
      json_doc: YAML.safe_load(json),
      multi_editable_choices: YAML.safe_load(choices).to_a.map { |k, v| [k.to_s, v.to_s] },
      multi_editable_list: list.split("\n")
    )
    item.save!
  end

  it 'shows an empty multi editable choices editor for a new row' do
    open_report_table
    click_add

    expect(find("tr.report-item-edit textarea[name=\"#{choices_field}\"]", visible: :all).value).to eq ''
  end

  it 'saves a new row and shows the saved values in the row' do
    open_report_table
    click_add

    type_into_editor('json_doc', "name: Created\nenabled: true")
    type_into_editor('multi_editable_choices', "apple: Apple\nbanana: Banana")
    find("tr.report-item-edit textarea[name=\"#{list_field}\"]", visible: :all).set("one\ntwo")
    submit_edit_row

    saved = saved_item
    expect(saved.json_doc).to eq('name' => 'Created', 'enabled' => true)
    expect(saved.multi_editable_choices).to eq([%w[apple Apple], %w[banana Banana]])
    expect(saved.multi_editable_list).to eq(%w[one two])

    row = "tr#report-item-#{saved.id}"
    find("#{row} td[data-col-type=\"json_doc\"] .report-yaml__caret").click
    expect(page).to have_css("#{row} td[data-col-type=\"json_doc\"] .report-yaml__caret.glyphicon-triangle-bottom")
    expect(page).to have_css("#{row} td[data-col-type=\"json_doc\"] .CodeMirror-line", text: 'Created', wait: 10)
    expect(page).to have_css("#{row} td[data-col-type=\"multi_editable_list\"]", text: 'one', wait: 10)
    expect(page).to have_css("#{row} td[data-col-type=\"multi_editable_list\"]", text: 'two', wait: 10)
    expect(page).to have_css("#{row} td[data-col-type=\"multi_editable_choices\"] li", text: 'apple: Apple', wait: 10)
  end

  it 'saves the [key, value] and single value forms of multi editable choices' do
    open_report_table
    click_add

    type_into_editor('multi_editable_choices', "- apple\n- [a, 1]")
    submit_edit_row

    saved = saved_item
    expect(saved.multi_editable_choices).to eq([%w[apple apple], %w[a 1]])

    open_saved_row_for_edit(saved)
    expect_code_editor_lines('multi_editable_choices', ['apple: apple', "a: '1'"])
  end

  it 'opens a saved row for editing with the saved values in each editor' do
    create_saved_row(json: "name: Created\nenabled: true", choices: "apple: Apple\nbanana: Banana", list: "one\ntwo")
    open_report_table
    open_saved_row_for_edit(saved_item)

    expect_code_editor_lines('multi_editable_choices', ['apple: Apple', 'banana: Banana'])
    expect_code_editor_lines('json_doc', ['name: Created', 'enabled: true'])
    expect(find("tr.report-item-edit textarea[name=\"#{list_field}\"]", visible: :all).value).to eq("one\ntwo")
  end

  it 'shows saved multi editable values as bulleted lists when the report runs' do
    create_saved_row(json: 'name: Created', choices: "apple: Apple\nbanana: Banana", list: "one\ntwo")
    open_report_table

    row = "tr#report-item-#{saved_item.id}"
    expect(page).to have_css("#{row} td[data-col-type=\"multi_editable_choices\"] li", count: 2, wait: 10)
    expect(page).to have_css("#{row} td[data-col-type=\"multi_editable_choices\"] li", text: 'apple: Apple')
    expect(page).to have_css("#{row} td[data-col-type=\"multi_editable_choices\"] li", text: 'banana: Banana')
    expect(page).to have_css("#{row} td[data-col-type=\"multi_editable_list\"] li", count: 2)
    expect(page).to have_css("#{row} td[data-col-type=\"multi_editable_list\"] li", text: 'one')
  end

  it 'shows saved values in the master record details as bulleted lists and a read-only YAML editor' do
    create_saved_row(json: "name: Created\nenabled: true", choices: "apple: Apple\nbanana: Banana", list: "one\ntwo")
    login
    visit "/masters/search?nav_q_id=#{@master.id}"
    dismiss_modal
    expect(page).to have_css("#master-#{@master.id}")
    expand_master_record_tab('details')

    details = '.details-item-type-dynamic-model--test-json-and-multi-choice-fields'
    expect(page).to have_css("#{details} li[data-field-name='multi_editable_choices'] li", count: 2, wait: 10)
    expect(page).to have_css("#{details} li[data-field-name='multi_editable_choices'] li", text: 'apple: Apple')
    expect(page).to have_css("#{details} li[data-field-name='multi_editable_list'] li", count: 2)
    expect(page).to have_css("#{details} li[data-field-name='json_doc'] .view-object-caret.caret-target-collapsed")
    find("#{details} li[data-field-name='json_doc'] .view-object-caret").click
    expect(page).to have_css("#{details} li[data-field-name='json_doc'] .view-object-caret.caret-target-expanded")
    expect(page).to have_css("#{details} li[data-field-name='json_doc'] li[data-field-name='name']", text: 'Created', wait: 10)
    expect(page).to have_css("#{details} li[data-field-name='json_doc'] li[data-field-name='enabled']")
  end

  it 'shows a text value saved from a report edit as text, not as HTML' do
    create_saved_row(json: 'name: Created', choices: 'apple: Apple', list: 'one')
    open_report_table
    open_saved_row_for_edit(saved_item)

    find("tr.report-item-edit [name*='[note_text]']", visible: :all).set('<b>bold</b> text')
    submit_edit_row

    row_cell = "tr#report-item-#{saved_item.id} td[data-col-type=\"note_text\"]"
    expect(page).to have_css(row_cell, text: '<b>bold</b> text', wait: 10)
    expect(page).to have_no_css("#{row_cell} b")
    expect(saved_item.note_text).to eq '<b>bold</b> text'
  end

  it 'updates the saved values when the row is edited' do
    create_saved_row(json: 'name: Created', choices: 'apple: Apple', list: 'one')
    open_report_table
    open_saved_row_for_edit(saved_item)
    expect_code_editor_lines('multi_editable_choices', ['apple: Apple'])

    type_into_editor('multi_editable_choices', 'cherry: Cherry')
    find("tr.report-item-edit textarea[name=\"#{list_field}\"]", visible: :all).set("three\nfour")
    submit_edit_row

    saved = saved_item
    expect(saved.multi_editable_choices).to eq([%w[cherry Cherry]])
    expect(saved.multi_editable_list).to eq(%w[three four])
  end

  it 'creates a record through a master record details form and saves the values' do
    login
    visit "/masters/search?nav_q_id=#{@master.id}"
    dismiss_modal
    expect(page).to have_css("#master-#{@master.id}")
    expand_master_record_tab('details')

    add_button = '.details-item-type-dynamic-model--test-json-and-multi-choice-fields .new-button-container a.btn'
    expect(page).to have_css(add_button)
    all(add_button).first.click

    form = 'form.new_dynamic_model_test_json_and_multi_choice_field'
    expect(page).to have_css(form, wait: 10)
    expect(page).to have_css("#{form} .CodeMirror", count: 2, wait: 10)
    finish_form_formatting
    type_into_form_editor(form, 'json_doc', "name: Created\nenabled: true")
    type_into_form_editor(form, 'multi_editable_choices', "apple: Apple\nbanana: Banana")
    find("#{form} textarea[name*='[multi_editable_list]']", visible: :all).set("one\ntwo")
    within(form) { click_button 'Save' }
    expect(page).to have_no_css(form, wait: 10)

    saved = saved_item
    expect(saved.json_doc).to eq('name' => 'Created', 'enabled' => true)
    expect(saved.multi_editable_choices).to eq([%w[apple Apple], %w[banana Banana]])
    expect(saved.multi_editable_list).to eq(%w[one two])
    expect(saved.master_id).to eq @master.id
  end
end

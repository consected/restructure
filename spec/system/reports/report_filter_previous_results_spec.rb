# frozen_string_literal: true

# Purpose: Browser (system) demonstration that the :filter_previous and :ids_filter_previous report SQL
# replacements work through the reports UI, as a user would use them.
#
# The flow:
#   1. A source report returns two of three masters, which stores them as the user's previous results.
#   2. A target report, using :filter_previous, lists the three masters from the search.
#      Without the "filter previous results" checkbox all three are shown; with it ticked only the two
#      previous results are shown.
#   3. A second target report, using :ids_filter_previous, shows the previous results only when the checkbox is ticked.
#      When it is not ticked the bound value is NULL, so no rows are returned.

require 'rails_helper'

describe 'report filter previous results', js: true do
  include ModelSupport
  include MasterSupport
  include FeatureSupport
  include ReportSupport

  before(:all) do
    change_setting('TwoFactorAuthDisabledForUser', true)
    change_setting('TwoFactorAuthDisabledForAdmin', true)
    SetupHelper.feature_setup
    seed_database
    @admin, = create_admin
    @user, @good_password = create_user
    setup_access :view_reports, resource_type: :general, access: :read
    setup_access :_all_reports_, resource_type: :report, access: :read
    let_user_create_master
    @previous_master = create_master
    @other_master = create_master
    @previous_master_too = create_master
    @reports = []

    master_ids = [@previous_master.id, @other_master.id, @previous_master_too.id].join(', ')

    @source_report = create_report(
      name: 'Previous results source',
      sql: <<~SQL.squish
        SELECT id AS master_id, 'Previous record ' || id || '.' AS previous_record
        FROM masters
        WHERE id IN (#{@previous_master.id}, #{@previous_master_too.id})
      SQL
    )

    @filter_previous_report = create_report(
      name: 'Filter previous target',
      sql: <<~SQL.squish
        SELECT t.master_id, 'Filtered record ' || t.master_id || '.' AS filtered_record
        FROM (SELECT id AS master_id FROM masters WHERE id IN (#{master_ids})) t
        :filter_previous
        ORDER BY t.master_id
      SQL
    )

    @ids_filter_previous_report = create_report(
      name: 'Ids filter previous target',
      sql: <<~SQL.squish
        SELECT t.master_id, 'Explicit record ' || t.master_id || '.' AS explicit_record
        FROM (SELECT id AS master_id FROM masters WHERE id IN (#{master_ids})) t
        WHERE t.master_id IN (:ids_filter_previous)
        ORDER BY t.master_id
      SQL
    )
  end

  after(:all) do
    @reports&.each { |report| report.update!(disabled: true, current_admin: @admin) }
  end

  before(:each) do
    login
    visit '/reports'
    finish_page_loading
    open_report_by_id(@source_report)
    run_report_table
  end

  it 'lists all masters from the search when filter previous results is not ticked' do
    open_target_report(@filter_previous_report)
    run_report_table

    expect_result_records('Filtered record', present: [@previous_master, @other_master, @previous_master_too])
  end

  it 'limits the results to the previous results when filter previous results is ticked' do
    open_target_report(@filter_previous_report)
    toggle_filter_previous_results(true)
    run_report_table

    expect_result_records('Filtered record',
                          present: [@previous_master, @previous_master_too],
                          absent: [@other_master])
  end

  it 'shows only the previous results through :ids_filter_previous, and no rows when not ticked' do
    open_target_report(@ids_filter_previous_report)
    toggle_filter_previous_results(true)
    run_report_table

    expect_result_records('Explicit record',
                          present: [@previous_master, @previous_master_too],
                          absent: [@other_master])

    # Running a report collapses the search form, so the user reopens it to change the checkbox
    click_link 'back to search form'
    finish_page_loading
    toggle_filter_previous_results(false)
    run_report_table

    expect_result_records('Explicit record', absent: [@previous_master, @other_master, @previous_master_too])
  end

  it 'shows the previous results list only below the checkbox, not in the results after a run' do
    open_target_report(@filter_previous_report)
    toggle_filter_previous_results(true)
    expect(page).to have_no_css('#filter_on_block', text: @filter_previous_report.name)
    run_report_table

    within('.data-results') { expect(page).to have_no_css('.well') }
    # The search form is hidden after a run, so go back to it. The box stays ticked, and the list now includes this run
    click_link 'back to search form'
    finish_page_loading
    expect(element_for_field('_filter_previous_', is_report: true)).to be_checked
    expect(page).to have_css('#filter_on_block .well', text: @filter_previous_report.name, wait: 10)
  end

  def create_report(name:, sql:)
    report = Report.create!(
      current_admin: @admin,
      name: "#{name} #{SecureRandom.hex(4)}",
      sql:,
      search_attrs: '',
      report_type: 'regular_report',
      disabled: false,
      searchable: false,
      auto: false
    )
    @reports << report
    report
  end

  def open_target_report(report)
    visit '/reports'
    finish_page_loading
    open_report_by_id(report)
  end

  # Ticking the checkbox loads the filter panel via AJAX, so set it explicitly.
  # The loaded panel is inserted above the run buttons and moves them, so wait for it to settle before any click.
  def toggle_filter_previous_results(value)
    element = element_for_field('_filter_previous_', is_report: true)
    scroll_into_view(element)
    value ? element.check : element.uncheck
    return unless value

    expect(page).to have_css('#filter_on_block .well', wait: 10)
    wait_for_ui_to_settle
  end

  # Capybara waits for the expected content, so the results of the latest run are checked, not a previous table
  def expect_result_records(label, present: [], absent: [])
    results = find('.report-results-block')
    present.each { |master| expect(results).to have_content("#{label} #{master.id}.") }
    absent.each { |master| expect(results).to have_no_content("#{label} #{master.id}.") }
  end
end

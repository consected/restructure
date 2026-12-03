# frozen_string_literal: true

# Admin Report Preview Columns Spec - Issue #1000
#
# Tests that the admin report page results preview shows column headers
# that are correctly aligned with the actual data columns returned by the query.
#
# Test 1 (existing): Basic column alignment for a simple report without edit_model.
#   The admin preview form submits an AJAX request through the admin controller.
#   Verifies th count == td count and data-col-type values align positionally.
#
# Test 2 (edit_model cache key bug): When a report has edit_model configured,
#   the table header is cached. The cache key does NOT include the editable? state.
#   When a non-embedded view caches the header WITH an extra <th> for the edit button,
#   and then the admin preview renders the same report (where @embedded_report=true
#   suppresses the edit column), the stale cached header is served with the extra <th>
#   but data rows don't have the extra <td>. This causes all column headers to be
#   shifted by one position. This test verifies header/data column counts match
#   even when edit_model is configured.
#
# Issue #1617 (admin report preview issues), additional examples:
#   - The "show SQL" link appears above the preview results table.
#   - The "filter previous results" checkbox appears in the preview form for a report using :filter_previous,
#     when the logged in user has a stored previous results list (a user session is needed for filtering).

require 'rails_helper'

describe 'admin report preview columns - Issue #1000', js: true, driver: $browser_driver do
  include ModelSupport
  include MasterSupport
  include AdminActionsSetup
  include FeatureSupport
  include ReportSupport

  before(:all) do
    SetupHelper.feature_setup
    ENV['FPHS_ADMIN_SETUP'] = 'yes'
    make_an_admin

    # Get the actual column names from the player_infos table as they would
    # appear in a `select *` query result
    @expected_columns = ActiveRecord::Base.connection.columns('player_infos').map(&:name)

    # Ensure there is data in player_infos for the preview to return results
    unless PlayerInfo.exists?
      create_user
      create_master
      PlayerInfo.create!(
        master: @master,
        first_name: 'test',
        last_name: 'user',
        current_user: @user
      )
    end

    # Create a simple report for testing column alignment
    @report = Report.create!(
      current_admin: @admin,
      name: "Preview Columns Test #{SecureRandom.hex(4)}",
      description: 'Test report for column alignment in admin preview',
      sql: 'select * from player_infos limit 10',
      search_attrs: '',
      disabled: false,
      report_type: 'regular_report',
      auto: false,
      searchable: false,
      position: nil
    )
  end

  after(:all) do
    @report&.update(disabled: true, current_admin: @admin) if @report&.persisted?
  end

  # Opens the admin edit form for the report, as an admin does before running a preview
  def open_admin_report_form(report)
    visit '/admin/reports'
    finish_page_loading

    within "#admin-item-#{report.id}" do
      find('a.edit-entity.glyphicon-pencil').click
    end

    expect(page).to have_css('#report_query_form', wait: 10)
  end

  it 'shows column headers matching the actual query columns in the correct order' do
    admin_sign_in_with_2fa
    open_admin_report_form(@report)

    # Click the "run" button to execute the preview
    within '#report_query_form' do
      click_button 'run'
    end

    # Wait for the AJAX response to load results into #embed_results_block
    expect(page).to have_css('#embed_results_block table.report-table', wait: 15)
    finish_page_loading

    within '#embed_results_block table.report-table' do
      # Check ALL th elements (including any edit-button columns) align with ALL td elements.
      all_header_cells = all('thead tr th')
      first_row_cells = all('tbody tr:first-child td')

      expect(all_header_cells.length).to eq(first_row_cells.length),
                                         "Header row has #{all_header_cells.length} columns but data row has #{first_row_cells.length} — " \
                                         'columns are visually misaligned'

      # Collect just the data column headers (with data-col-type attribute)
      data_header_cells = all('thead th.table-header')
      header_col_types = data_header_cells.map { |th| th[:'data-col-type'] }

      # Verify we got headers for all expected columns
      expect(data_header_cells.length).to eq(@expected_columns.length),
                                          "Expected #{@expected_columns.length} column headers but found #{data_header_cells.length}"

      # Verify each header's data-col-type matches the expected column name in order
      @expected_columns.each_with_index do |expected_col, i|
        expect(header_col_types[i]).to eq(expected_col),
                                       "Header at position #{i} has data-col-type '#{header_col_types[i]}' " \
                                       "but expected '#{expected_col}'. " \
                                       "Full header order: #{header_col_types.inspect}"
      end

      # Verify the first data row's td data-col-type values align positionally with headers
      data_cells = all('tbody tr:first-child td.report-el')
      expect(data_cells.length).to eq(@expected_columns.length),
                                   "Expected #{@expected_columns.length} data cells but found #{data_cells.length}"

      data_cells.each_with_index do |td, i|
        td_col_type = td[:'data-col-type']
        expect(td_col_type).to eq(header_col_types[i]),
                               "Data cell at position #{i} has data-col-type '#{td_col_type}' " \
                               "but header has '#{header_col_types[i]}'"
      end
    end
  end

  it 'shows the show SQL link above the preview results table - Issue #1617' do
    admin_sign_in_with_2fa
    open_admin_report_form(@report)

    within '#report_query_form' do
      click_button 'run'
    end

    expect(page).to have_css('#embed_results_block table.report-table', wait: 15)
    finish_page_loading

    within '#embed_results_block' do
      expect(page).to have_link('show SQL')
      # The link sits above the results block, not inside it
      within('.report-results-block') { expect(page).to have_no_link('show SQL') }
    end
  end

  it 'shows the SQL as a read-only CodeMirror block in the preview - Issue #1617' do
    admin_sign_in_with_2fa
    open_admin_report_form(@report)

    within '#report_query_form' do
      click_button 'run'
    end

    expect(page).to have_css('#embed_results_block table.report-table', wait: 15)
    finish_page_loading

    within('#embed_results_block') { click_link 'show SQL' }
    expect(page).to have_css('#embed_results_block .clean-sql .CodeMirror', wait: 10)

    editor = '#embed_results_block .clean-sql .CodeMirror'
    expect(page.evaluate_script("document.querySelector('#{editor}').CodeMirror.getOption('readOnly')")).to be true
    expect(page.evaluate_script("document.querySelector('#{editor}').CodeMirror.getValue()")).to include('player_infos')
  end

  context 'with a previous results list for the logged in user - Issue #1617' do
    before(:all) do
      # A user session is needed for filter previous results. The user is signed in with login_as. create_user also
      # sets @good_email and @good_password, so the admin's values are kept for admin_sign_in_with_2fa.
      change_setting('TwoFactorAuthDisabledForUser', true)
      admin_email = @good_email
      admin_password = @good_password
      @user, = create_user
      @good_email = admin_email
      @good_password = admin_password
      setup_access :view_reports, resource_type: :general, access: :read, user: @user
      setup_access :_all_reports_, resource_type: :report, access: :read, user: @user

      @source_report = create_filter_previous_report('Previous results source', 'select 1 as master_id')
      @filter_report = create_filter_previous_report(
        'Filter previous preview',
        'select t.master_id from (select 1 as master_id) t :filter_previous'
      )
    end

    after(:all) do
      [@source_report, @filter_report].each do |report|
        report.update(disabled: true, current_admin: @admin) if report.persisted?
      end
    end

    before(:each) do
      # The user run stores the previous results list for this user, then the admin signs in to preview
      login_as(@user, scope: :user)
      visit '/reports'
      finish_page_loading
      open_report_by_id(@source_report)
      run_report_table

      admin_sign_in_with_2fa
    end

    def create_filter_previous_report(name, sql)
      Report.create!(
        current_admin: @admin,
        name: "#{name} #{SecureRandom.hex(4)}",
        description: 'Test report for filter previous in admin preview',
        sql:,
        search_attrs: '',
        disabled: false,
        report_type: 'regular_report',
        auto: false,
        searchable: false,
        position: nil
      )
    end

    it 'shows the filter previous results checkbox in the admin preview form - Issue #1617' do
      open_admin_report_form(@filter_report)

      expect(page).to have_css("input[type='checkbox'][name='search_attrs[_filter_previous_]']")
    end

    it 'loads the previous results list when the filter previous checkbox is ticked in the admin preview - Issue #1617' do
      open_admin_report_form(@filter_report)

      element_for_field('_filter_previous_', is_report: true).check
      expect(page).to have_css('#filter_on_block .well', wait: 10)
      expect(page).to have_no_css('#filter_on_block', text: @filter_report.name)

      within('#report_query_form') { click_button 'run' }
      expect(page).to have_css('#embed_results_block table.report-table', wait: 15)
      # The list is only shown below the checkbox, not repeated in the results
      expect(page).to have_no_css('#embed_results_block .well')
      # The box stays ticked after the run, and the list now includes the report that was just run
      expect(element_for_field('_filter_previous_', is_report: true)).to be_checked
      expect(page).to have_css('#filter_on_block .well', text: @filter_report.name, wait: 10)
    end
  end

  context 'with edit_model configured on the report' do
    before(:all) do
      # Create a report WITH edit_model so that editable? returns true in non-embedded contexts
      @editable_report = Report.create!(
        current_admin: @admin,
        name: "Editable Preview Test #{SecureRandom.hex(4)}",
        description: 'Test report for editable column alignment in admin preview',
        sql: 'select * from player_infos limit 10',
        search_attrs: '',
        disabled: false,
        report_type: 'regular_report',
        auto: false,
        searchable: false,
        position: nil,
        edit_model: 'player_infos',
        edit_field_names: 'first_name,last_name'
      )

      # Clear the cache to remove any stale entries from previous test runs,
      # so we get a clean slate for testing cache behavior.
      Rails.cache.clear
    end

    after(:all) do
      @editable_report&.update(disabled: true, current_admin: @admin) if @editable_report&.persisted?
    end

    it 'shows header column count matching data column count even with edit_model set' do
      admin_sign_in_with_2fa

      visit '/admin/reports'
      finish_page_loading

      # Click the edit button for our editable test report
      within "#admin-item-#{@editable_report.id}" do
        find('a.edit-entity.glyphicon-pencil').click
      end

      # Wait for the edit form to load via AJAX
      expect(page).to have_css('#report_query_form', wait: 10)

      # Click the "run" button to execute the preview
      within '#report_query_form' do
        click_button 'run'
      end

      # Wait for the AJAX response to load results into #embed_results_block
      expect(page).to have_css('#embed_results_block table.report-table', wait: 15)
      finish_page_loading

      within '#embed_results_block table.report-table' do
        # The critical assertion: th count must equal td count in the first data row.
        # If the cache key doesn't include editable state, a stale cached header with
        # the edit-button-column <th> will be served but data rows won't have the
        # matching <td>, causing a count mismatch.
        all_header_cells = all('thead tr th')
        first_row_cells = all('tbody tr:first-child td')

        expect(all_header_cells.length).to eq(first_row_cells.length),
                                           "Header row has #{all_header_cells.length} columns but data row has #{first_row_cells.length} — " \
                                           'column misalignment detected (likely stale cached header with edit-button-column <th>)'

        # The admin preview should NOT have an edit-button-column header since @embedded_report is set
        edit_button_headers = all('thead th.edit-button-column', minimum: 0)
        expect(edit_button_headers.length).to eq(0),
                                              'Admin preview should not show edit-button-column header when @embedded_report is set'

        # Verify positional alignment of data column headers with data cells
        data_header_cells = all('thead th.table-header')
        data_cells = all('tbody tr:first-child td.report-el')
        expect(data_header_cells.length).to eq(data_cells.length),
                                            "Data header count (#{data_header_cells.length}) != data cell count (#{data_cells.length})"

        data_header_cells.each_with_index do |th, i|
          th_col = th[:'data-col-type']
          td_col = data_cells[i][:'data-col-type']
          expect(th_col).to eq(td_col),
                            "Header at position #{i} has data-col-type '#{th_col}' " \
                            "but data cell has '#{td_col}' — columns are shifted"
        end
      end
    end

    it 'shows a visual indicator on the Edit table data button when fields are configured' do
      admin_sign_in_with_2fa

      visit '/admin/reports'
      finish_page_loading

      # Click the edit button for our editable test report (which has edit_model set)
      within "#admin-item-#{@editable_report.id}" do
        find('a.edit-entity.glyphicon-pencil').click
      end

      # Wait for the edit form to load
      expect(page).to have_css('#report_query_form', wait: 10)

      # The "Edit table data?" button should have a visual indicator (btn-info class and check icon)
      edit_table_btn = find('a[href="#edit_table_block"]')
      expect(edit_table_btn[:class]).to include('btn-info'),
                                        'Edit table data button should have btn-info class when edit table fields are configured'
      expect(edit_table_btn).to have_css('.glyphicon-ok'),
                                'Edit table data button should show a check icon when edit table fields are configured'
    end
  end
end

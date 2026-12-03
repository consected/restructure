# frozen_string_literal: true

# Purpose: regression guard for Issue #1617. On the user report page (/reports/:id), an admin who runs a report sees the
# "show SQL" link above the results, and the SQL is shown as a read-only CodeMirror block. This must keep working when the
# admin preview is fixed.
#
# The admin and a user are both logged in. The reports index lists reports for the user session, so the report is opened
# from the index, as a user would open it.

require 'rails_helper'

describe 'report page show SQL link for admins - Issue #1617', js: true do
  include AdminActionsSetup
  include FeatureSupport
  include ModelSupport
  include ReportSupport

  before(:all) do
    change_setting('TwoFactorAuthDisabledForUser', true)
    SetupHelper.feature_setup
    # create_user is called before make_an_admin, because both set @good_email and @good_password
    @user, = create_user
    setup_access :view_reports, resource_type: :general, access: :read, user: @user
    setup_access :_all_reports_, resource_type: :report, access: :read, user: @user

    ENV['FPHS_ADMIN_SETUP'] = 'yes'
    make_an_admin

    @report = Report.create!(
      current_admin: @admin,
      name: "Report page show SQL #{SecureRandom.hex(4)}",
      description: 'Test report for the show SQL link on the report page',
      sql: 'select 1 as show_sql_value',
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

  it 'shows the show SQL link when an admin runs the report page - Issue #1617' do
    run_report_as_admin

    expect(page).to have_link('show SQL')
  end

  it 'shows the SQL as a read-only CodeMirror block for an admin on the report page - Issue #1617' do
    run_report_as_admin

    # Running the report scrolls the page to the results, so let that finish before bringing the link into view
    # Running the report scrolls the page down to the results. An admin scrolls back up to find the SQL link,
    # so do the same here before clicking it.
    wait_for_ui_to_settle
    page.execute_script('window.scrollTo(0, 0)')
    link = find_link('show SQL')
    scroll_into_view(link)
    link.click
    expect(page).to have_css('.clean-sql .CodeMirror', wait: 10)

    editor = '.clean-sql .CodeMirror'
    expect(page.evaluate_script("document.querySelector('#{editor}').CodeMirror.getOption('readOnly')")).to be true
    expect(page.evaluate_script("document.querySelector('#{editor}').CodeMirror.getValue()")).to include('show_sql_value')
  end

  def run_report_as_admin
    admin_sign_in_with_2fa
    login_as(@user, scope: :user)

    visit '/reports'
    finish_page_loading
    open_report_by_id(@report)
    run_report_table
  end
end

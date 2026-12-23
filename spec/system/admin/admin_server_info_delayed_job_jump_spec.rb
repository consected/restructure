# frozen_string_literal: true

# Admin Server Info: delayed job section linked from the admin jobs summary
#
# Tests that the "Delayed job status on the server info page" link on the jobs page opens the
# Delayed Job panel on the server info page.
#
# Issue: https://github.com/consected/restructure/issues/1703

require 'rails_helper'

describe 'admin server info delayed job link from job reviews', js: true, driver: $browser_driver do
  include ModelSupport
  include AdminActionsSetup
  include FeatureSupport

  before(:all) do
    SetupHelper.feature_setup
    ENV['FPHS_ADMIN_SETUP'] = 'yes'
    make_an_admin
  end

  it 'opens the delayed job section on the server info page from the summary' do
    admin_sign_in_with_2fa
    visit '/admin/job_reviews'
    finish_page_loading

    click_link 'Delayed job status on the server info page'
    finish_page_loading

    expect(page).to have_css('#collapse-delayed-job.in', wait: 10)
    expect(page).to have_content('Workers Available')
  end
end

# frozen_string_literal: true

# Admin Job Reviews: queue summary panel
#
# Tests that a locked, non-failed job listed in the summary panel on the admin
# jobs page links to the jobs index filtered to that job, and that other jobs
# are excluded from the filtered view.
#
# Issue: https://github.com/consected/restructure/issues/1699

require 'rails_helper'

describe 'admin job reviews summary panel', js: true, driver: $browser_driver do
  include ModelSupport
  include AdminActionsSetup
  include FeatureSupport

  before(:all) do
    SetupHelper.feature_setup
    ENV['FPHS_ADMIN_SETUP'] = 'yes'
    make_an_admin
  end

  it 'filters the jobs index to a locked job linked from the summary panel' do
    locked_job = Delayed::Job.create!(handler: 'locked job summary system spec', run_at: 1.hour.from_now,
                                      locked_at: Time.current)
    other_job = Delayed::Job.create!(handler: 'other job summary system spec', run_at: 1.hour.from_now)

    admin_sign_in_with_2fa
    visit '/admin/job_reviews'
    finish_page_loading

    within '.job-review-summary__counts' do
      find(:link, href: admin_job_reviews_path(filter: { failed: 'false', locked: 'true' })).click
    end
    finish_page_loading

    expect(page).to have_css("#admin-item-#{locked_job.id}", wait: 10)
    expect(page).not_to have_css("#admin-item-#{other_job.id}")
  end
end

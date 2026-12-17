# frozen_string_literal: true

# Specs for the queue summary panel on the admin jobs index.
require 'rails_helper'

RSpec.describe Admin::JobReviewsController, type: :controller do
  render_views

  before_each_login_admin

  it 'renders queue counts and a filter link for each locked, non-failed job' do
    Delayed::Job.create!(handler: 'pending job', run_at: 1.hour.from_now)
    Delayed::Job.create!(handler: 'failed job', run_at: 1.hour.from_now, failed_at: Time.current)
    locked_job = Delayed::Job.create!(
      handler: 'locked job',
      run_at: 1.hour.from_now,
      locked_at: Time.current
    )
    Delayed::Job.create!(
      handler: 'failed locked job',
      run_at: 1.hour.from_now,
      locked_at: Time.current,
      failed_at: Time.current
    )

    get :index

    expect(response).to have_http_status(:ok)
    summary = Nokogiri::HTML.fragment(response.body).at_css('.job-review-summary')

    expect(summary.text).to include('Queue length: 4', 'Failed: 2', 'Pending: 1')
    locked_links = summary.css('.job-review-summary__locked-jobs a')
    expect(locked_links.map(&:text)).to eq([locked_job.id.to_s])
    expect(locked_links.first['href']).to eq(admin_job_reviews_path(filter: { id: locked_job.id }))
  end
end

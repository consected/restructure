# frozen_string_literal: true

# Specs for the queue summary panel on the admin jobs index.
require 'rails_helper'

RSpec.describe Admin::JobReviewsController, type: :controller do
  render_views

  before_each_login_admin

  it 'renders queue counts as links that filter the jobs index' do
    Delayed::Job.create!(handler: 'pending job', run_at: 1.hour.from_now)
    Delayed::Job.create!(handler: 'failed job', run_at: 1.hour.from_now, failed_at: Time.current)
    Delayed::Job.create!(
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
    summary = Nokogiri::HTML.fragment(response.body).at_css('.job-review-summary__counts')
    counts = summary.css('a').map { |link| [link.text, link['href']] }

    expect(summary.text.squish).to include('Queue length 4')
    expect(counts).to contain_exactly(
      ['2', admin_job_reviews_path(filter: { failed: 'true' })],
      ['1', admin_job_reviews_path(filter: { failed: 'false', locked: 'false' })],
      ['1', admin_job_reviews_path(filter: { failed: 'false', locked: 'true' })]
    )
  end

  it 'shows zero counts rather than leaving them blank' do
    Delayed::Job.delete_all
    Delayed::Job.create!(handler: 'pending job', run_at: 1.hour.from_now)

    get :index

    counts = Nokogiri::HTML.fragment(response.body).at_css('.job-review-summary__counts').css('a').map(&:text)
    expect(counts).to eq(['0', '1', '0'])
  end
end

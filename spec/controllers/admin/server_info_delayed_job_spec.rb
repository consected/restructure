# frozen_string_literal: true

# These specs verify that the server information page summarizes delayed jobs
# and live worker processes, and links admins to the relevant job review pages.
require 'rails_helper'

RSpec.describe Admin::ServerInfoController, type: :controller do
  render_views

  before_each_login_admin

  def create_delayed_job(attributes = {})
    Delayed::Job.create!(
      {
        handler: "--- !ruby/object:RecurringBatchTask\ntest\n",
        run_at: 1.hour.from_now
      }.merge(attributes)
    )
  end

  it 'shows the queue, failed, and pending counts and links only active locked jobs' do
    expected_queue_length = Delayed::Job.count + 4
    expected_failed_count = Delayed::Job.where.not(failed_at: nil).count + 2
    expected_pending_count = Delayed::Job.where(failed_at: nil, locked_at: nil).count + 1
    expected_locked_count = Delayed::Job.where(failed_at: nil).where.not(locked_at: nil).count + 1
    unlocked_job = create_delayed_job
    failed_job = create_delayed_job(failed_at: Time.current)
    active_job = create_delayed_job(locked_at: 2.minutes.ago)
    failed_locked_job = create_delayed_job(failed_at: Time.current, locked_at: 3.minutes.ago)

    get :index

    expect(response).to have_http_status(:ok)
    expect(response.body).to have_selector('#collapse-delayed-job')
    panel = response.parsed_body.at_css('#collapse-delayed-job')
    panel_text = panel.text.squish

    expect(panel_text).to include("Queue length #{expected_queue_length}")
    counts = panel.css('.job-review-summary__counts a').map { |link| [link.text, link['href']] }
    expect(counts).to include(
      [expected_failed_count.to_s, admin_job_reviews_path(filter: { failed: 'true' })],
      [expected_pending_count.to_s, admin_job_reviews_path(filter: { failed: 'false', locked: 'false' })],
      [expected_locked_count.to_s, admin_job_reviews_path(filter: { failed: 'false', locked: 'true' })],
      [expected_queue_length.to_s, admin_job_reviews_path]
    )
    job_links = panel.css('a').map { |link| [link['href'], link.text] }
    expect(job_links).to include([admin_job_reviews_path(filter: { id: active_job.id }), active_job.id.to_s])
    expect(job_links.map(&:first)).not_to include(
      admin_job_reviews_path(filter: { id: unlocked_job.id }),
      admin_job_reviews_path(filter: { id: failed_job.id }),
      admin_job_reviews_path(filter: { id: failed_locked_job.id })
    )
    expect(panel_text).to match(/running for \d+ minutes/)
  end

  it 'groups live workers by hostname and shows each worker process details' do
    started_at = Time.zone.parse('2026-12-17 10:00:00')
    DelayedJobProcesses.register(
      worker_id: 'worker-a-one', hostname: 'worker-a', pid: 1234, queues: %w[default urgent], started_at:
    )
    DelayedJobProcesses.register(
      worker_id: 'worker-a-two', hostname: 'worker-a', pid: 1235, queues: ['default'], started_at:
    )
    DelayedJobProcesses.register(
      worker_id: 'worker-b-one', hostname: 'worker-b', pid: 2345, queues: ['urgent'], started_at:
    )

    get :index

    expect(response).to have_http_status(:ok)
    panel_text = response.parsed_body.at_css('#collapse-delayed-job').text.squish
    expect(panel_text).to include('Workers Available: 3')
    expect(panel_text).to include('worker-a', '2 workers', '1234', '1235', 'default, urgent', started_at.strftime('%Y-%m-%d %H:%M:%S'))
    expect(panel_text).to include('worker-b', '1 worker', '2345', 'urgent')
  end

  it 'shows all queues for a worker that is not restricted to named queues' do
    DelayedJobProcesses.register(
      worker_id: 'worker-any', hostname: 'worker-any', pid: 3456, queues: [], started_at: Time.current
    )

    get :index

    row = response.parsed_body.at_css('#collapse-delayed-job table tbody tr')
    expect(row.css('td')[1].text.strip).to eq('all queues')
  end

  it 'offers a restart button under the workers count' do
    get :index

    form = response.parsed_body.at_css('#collapse-delayed-job form#form-restart-dj-delayed-job')
    expect(form).to be_present
    expect(URI(form['action']).path).to eq(admin_app_types_restart_delayed_job_path)
    expect(form.at_css('input[type="submit"]')['value']).to eq('Restart DelayedJob')
  end

  it 'keeps the delayed job panel collapsed and links back to all jobs' do
    get :index

    expect(response).to have_http_status(:ok)
    expect(response.body).to have_selector('#collapse-delayed-job.panel-collapse.collapse:not(.in)')
    expect(response.body).to have_selector("a[href='#{admin_job_reviews_path}']")
  end

  it 'still renders the server info page when worker reporting fails' do
    allow(DelayedJobProcess).to receive(:where).and_raise(ActiveRecord::StatementInvalid, 'database unavailable')

    get :index

    expect(response).to have_http_status(:ok)
    panel_text = response.parsed_body.at_css('#collapse-delayed-job').text.squish
    expect(panel_text).to include('Workers Available: 0', 'No live workers registered')
  end
end

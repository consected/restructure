# frozen_string_literal: true

# Verify the admin message notifications list links each unsent notification to its background job,
# but not sent notifications, and only for admins who can see Background Jobs.
require 'rails_helper'

RSpec.describe Admin::MessageNotificationsController, type: :controller do
  render_views

  before_each_login_admin

  def create_notification(status: nil)
    notification = Messaging::MessageNotification.new(status:, subject: 'Test subject', message_type: :email)
    notification.save!(validate: false)
    notification
  end

  def create_job_for(notification, failed: false)
    handler = <<~YAML
      --- !ruby/object:ActiveJob::QueueAdapters::DelayedJobAdapter::JobWrapper
      job_data:
        job_class: HandleMessageNotificationJob
        arguments:
        - _aj_globalid: #{notification.to_global_id}
    YAML

    Delayed::Job.create!(handler:, run_at: 1.hour.from_now, failed_at: (Time.current if failed))
  end

  def job_link_for(job)
    Nokogiri::HTML.fragment(response.body).css("a[href='#{admin_job_reviews_path(filter: { id: job.id })}']")
  end

  it 'links a pending notification to its queued background job' do
    notification = create_notification
    job = create_job_for(notification)

    get :index

    expect(response.body).to include('Test subject')
    expect(job_link_for(job).text).to eq("#{job.id} (queued)")
  end

  it 'links a failed notification to its failed background job' do
    notification = create_notification(status: Messaging::MessageNotification::StatusFailed)
    job = create_job_for(notification, failed: true)

    get :index

    expect(response.body).to include('Test subject')
    expect(job_link_for(job).text).to eq("#{job.id} (failed)")
  end

  it 'does not link a sent notification to its background job' do
    notification = create_notification(status: Messaging::MessageNotification::StatusComplete)
    job = create_job_for(notification)

    get :index

    expect(response.body).to include('Test subject')
    expect(job_link_for(job)).to be_empty
  end
end

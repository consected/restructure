# frozen_string_literal: true

require 'rails_helper'

# Verify failed jobs can be rerun from their admin edit view without changing other jobs.
RSpec.describe Admin::JobReviewsController, type: :controller do
  render_views

  before_each_login_admin

  def create_job(failed_at:)
    Messaging::JobReview.create!(
      handler: "--- !ruby/object:RecurringBatchTask\n",
      run_at: 1.hour.ago,
      attempts: 4,
      failed_at: failed_at,
      locked_at: 30.minutes.ago,
      last_error: 'Previous failure',
      locked_by: 'worker'
    )
  end

  describe 'POST #rerun' do
    it 'resets only the selected failed job and redirects with a notice' do
      failed_job = create_job(failed_at: 1.hour.ago)
      other_job = create_job(failed_at: 2.hours.ago)

      post :rerun, params: { id: failed_job.id }

      expect(response).to redirect_to(admin_job_reviews_path)
      expect(flash[:notice]).to eq("Rerun job #{failed_job.id}")
      expect(failed_job.reload).to have_attributes(
        attempts: 0,
        failed_at: nil,
        locked_at: nil,
        last_error: nil,
        locked_by: nil
      )
      expect(other_job.reload).to have_attributes(
        attempts: 4,
        failed_at: be_present,
        locked_at: be_present,
        last_error: 'Previous failure',
        locked_by: 'worker'
      )
    end
  end

  describe 'GET #edit' do
    it 'shows the rerun button only for a failed job' do
      failed_job = create_job(failed_at: 1.hour.ago)
      runnable_job = create_job(failed_at: nil)

      get :edit, params: { id: failed_job.id }

      expect(response).to have_http_status(:ok)
      expect(response.body).to have_button('Rerun failed job')

      get :edit, params: { id: runnable_job.id }

      expect(response).to have_http_status(:ok)
      expect(response.body).not_to have_button('Rerun failed job')
    end
  end
end

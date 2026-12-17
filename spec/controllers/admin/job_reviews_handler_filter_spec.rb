# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Admin::JobReviewsController, type: :controller do
  include ModelSupport

  before :each do
    create_admin
    @controller.instance_variable_set(:@current_admin, @admin)
  end

  describe 'filtered_primary_model method' do
    it 'filters jobs by handler GlobalID when search_attrs[handler] is provided' do
      # Create two test jobs with different handlers containing GlobalIDs
      gid1 = 'gid://fpa1/DynamicModel/123'
      gid2 = 'gid://fpa1/DynamicModel/456'

      job1 = Delayed::Job.create!(
        handler: "--- !ruby/object:RecurringBatchTask\nrecurring_job_data:\n  dynamic_def: #{gid1}\n",
        run_at: 1.hour.from_now
      )

      job2 = Delayed::Job.create!(
        handler: "--- !ruby/object:RecurringBatchTask\nrecurring_job_data:\n  dynamic_def: #{gid2}\n",
        run_at: 1.hour.from_now
      )

      # Simulate controller params
      allow(@controller).to receive(:params).and_return(
        ActionController::Parameters.new(search_attrs: { handler: gid1 })
      )

      # Call the filtering method directly
      filtered = @controller.send(:filtered_primary_model)

      # Check that the filtered results only include job1
      expect(filtered.pluck(:id)).to include(job1.id)
      expect(filtered.pluck(:id)).not_to include(job2.id)
    end

    it 'returns all jobs when no handler filter is provided' do
      # Create test jobs
      job1 = Delayed::Job.create!(
        handler: "--- !ruby/object:RecurringBatchTask\ntest1\n",
        run_at: 1.hour.from_now
      )

      job2 = Delayed::Job.create!(
        handler: "--- !ruby/object:RecurringBatchTask\ntest2\n",
        run_at: 1.hour.from_now
      )

      # Simulate controller params without handler filter
      allow(@controller).to receive(:params).and_return(
        ActionController::Parameters.new({})
      )

      # All jobs should be included
      filtered = @controller.send(:filtered_primary_model)
      expect(filtered.pluck(:id)).to include(job1.id, job2.id)
    end

    it 'handles URL-encoded GlobalIDs in handler filter' do
      gid = 'gid://fpa1/DynamicModel/789'

      job = Delayed::Job.create!(
        handler: "--- !ruby/object:RecurringBatchTask\nrecurring_job_data:\n  dynamic_def: #{gid}\n",
        run_at: 1.hour.from_now
      )

      # Simulate controller params with URL-encoded handler filter
      # Note: params automatically decodes, so we pass the decoded version
      allow(@controller).to receive(:params).and_return(
        ActionController::Parameters.new(search_attrs: { handler: gid })
      )

      filtered = @controller.send(:filtered_primary_model)
      expect(filtered.pluck(:id)).to include(job.id)
    end
  end

  describe 'GET #index with filter[job_id] param' do
    before_each_login_admin

    it 'returns only the matching job when filter[job_id] is the ActiveJob UUID (mirrors failure notification link)' do
      job_id = SecureRandom.uuid
      other_job_id = SecureRandom.uuid

      matched_handler = <<~YAML
        --- !ruby/object:ActiveJob::QueueAdapters::DelayedJobAdapter::JobWrapper
        job_data:
          job_class: SomeBackgroundJob
          job_id: #{job_id}
          queue_name: default
          arguments: []
          executions: 0
      YAML
      other_handler = <<~YAML
        --- !ruby/object:ActiveJob::QueueAdapters::DelayedJobAdapter::JobWrapper
        job_data:
          job_class: SomeBackgroundJob
          job_id: #{other_job_id}
          queue_name: default
          arguments: []
          executions: 0
      YAML

      matched_job = Delayed::Job.create!(handler: matched_handler, run_at: 1.hour.from_now, failed_at: Time.now)
      other_job = Delayed::Job.create!(handler: other_handler, run_at: 1.hour.from_now, failed_at: Time.now)

      # This mirrors the URL embedded in job failure notification emails:
      # /admin/job_reviews?filter[job_id]=<uuid>
      get :index, params: { filter: { job_id: job_id } }

      expect(response).to be_successful
      ids = assigns(:messaging__job_reviews).map(&:id)
      expect(ids).to include(matched_job.id)
      expect(ids).not_to include(other_job.id)
    end

    it 'returns an empty list when filter[job_id] does not match any job' do
      get :index, params: { filter: { job_id: SecureRandom.uuid } }

      expect(response).to be_successful
      expect(assigns(:messaging__job_reviews).to_a).to be_empty
    end
  end

  describe 'GET #index with locked-job filters' do
    render_views
    before_each_login_admin

    it 'returns only locked jobs that have not failed' do
      locked_job = Delayed::Job.create!(
        handler: "--- !ruby/object:RecurringBatchTask\nrunning\n",
        run_at: 1.hour.from_now,
        locked_at: 5.minutes.ago
      )
      unlocked_job = Delayed::Job.create!(
        handler: "--- !ruby/object:RecurringBatchTask\nqueued\n",
        run_at: 1.hour.from_now
      )
      failed_job = Delayed::Job.create!(
        handler: "--- !ruby/object:RecurringBatchTask\nfailed\n",
        run_at: 1.hour.from_now,
        locked_at: 1.minute.ago,
        failed_at: Time.current
      )

      get :index, params: { filter: { locked: 'true', failed: 'false' } }

      expect(response).to be_successful
      job_ids = assigns(:messaging__job_reviews).pluck(:id)
      expect(job_ids).to include(locked_job.id)
      expect(job_ids).not_to include(unlocked_job.id, failed_job.id)
      hidden_filters = response.parsed_body.css('input[type="hidden"]').to_h do |input|
        [input['name'], input['value']]
      end
      expect(hidden_filters).to include('filter[locked]' => 'true', 'filter[failed]' => 'false')
    end

    it 'returns only unlocked jobs when locked is false' do
      locked_job = Delayed::Job.create!(
        handler: "--- !ruby/object:RecurringBatchTask\nrunning\n",
        run_at: 1.hour.from_now,
        locked_at: 5.minutes.ago
      )
      unlocked_job = Delayed::Job.create!(
        handler: "--- !ruby/object:RecurringBatchTask\nqueued\n",
        run_at: 1.hour.from_now
      )

      get :index, params: { filter: { locked: 'false' } }

      expect(response).to be_successful
      job_ids = assigns(:messaging__job_reviews).pluck(:id)
      expect(job_ids).to include(unlocked_job.id)
      expect(job_ids).not_to include(locked_job.id)
    end

    it 'renders running time for locked jobs and leaves it blank for unlocked jobs' do
      locked_job = Delayed::Job.create!(
        handler: "--- !ruby/object:RecurringBatchTask\nrunning\n",
        run_at: 1.hour.from_now,
        locked_at: 5.minutes.ago
      )
      unlocked_job = Delayed::Job.create!(
        handler: "--- !ruby/object:RecurringBatchTask\nqueued\n",
        run_at: 1.hour.from_now
      )

      get :index

      expect(response).to be_successful
      document = response.parsed_body
      locked_cell = document.at_css("#admin-item-#{locked_job.id} [data-extra-index-col='Running time']")
      unlocked_cell = document.at_css("#admin-item-#{unlocked_job.id} [data-extra-index-col='Running time']")

      expect(locked_cell.text.strip).to eq('5 minutes')
      expect(unlocked_cell.text.strip).to be_empty
    end

    it 'links to the filter for locked jobs that have not failed' do
      get :index

      expect(response).to be_successful
      document = response.parsed_body
      link = document.css('a').find { |anchor| anchor.text.include?('locked and not failed') }

      expect(link).to be_present
      filter = Rack::Utils.parse_nested_query(URI(link['href']).query).fetch('filter')
      expect(filter).to include('locked' => 'true', 'failed' => 'false')
    end
  end
end

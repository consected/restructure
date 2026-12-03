# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Redcap::ProjectAdmin, type: :model do
  around do |example|
    if example.metadata[:queue_adapter_test]
      original_adapter = ActiveJob::Base.queue_adapter
      ActiveJob::Base.queue_adapter = :test
      example.run
      ActiveJob::Base.queue_adapter = original_adapter
    else
      example.run
    end
  end

  before_all do
    change_setting('AllowDynamicMigrations', true)
  end

  before :example do
    # Just in case a previous example changed it and failed to change it back
    change_setting('AllowDynamicMigrations', true)

    @bad_admin, = create_admin
    @bad_admin.update! disabled: true
  end

  include_context 'with redcap project admins'

  it 'requires an admin' do
    expect do
      Redcap::ProjectAdmin.create! current_admin: nil, name: 'test', api_key: 'abc', server_url: @project[:server_url],
                                   study: 'Q2 Demo'
    end
      .to raise_error('Current admin not set')

    expect do
      Redcap::ProjectAdmin.create! current_admin: @bad_admin, name: 'test', api_key: 'abc',
                                   server_url: @project[:server_url], study: 'Q2 Demo'
    end
      .to raise_error('Admin not enabled')
  end

  it 'has a name that cannot be duplicated within a study' do
    name = @projects.first[:name]
    expect(name).to be_present

    expect(Redcap::ProjectAdmin.active.where(name:, study: 'Q2').first).not_to be_nil

    res = Redcap::ProjectAdmin.new current_admin: @admin, name:, api_key: 'abc', server_url: @project[:server_url],
                                   study: 'Q2'
    expect(res.save).to eq false
    expect(res.errors).to include :name
  end

  it 'has a study, name, api_key and server_url that must be present' do
    res = Redcap::ProjectAdmin.new current_admin: @admin, name: nil, api_key: nil, server_url: nil, study: nil
    expect(res.save).to eq false
    expect(res.errors).to include :study
    expect(res.errors).to include :name
    # expect(res.errors).to include :api_key
    expect(res.errors).to include :server_url
  end

  it 'encrypts the api_key in the database' do
    Redcap::ProjectAdmin.update_all(disabled: true)

    p = @projects.first
    rc = Redcap::ProjectAdmin.create! current_admin: @admin,
                                      name: p[:name],
                                      api_key: p[:api_key],
                                      server_url: p[:server_url],
                                      study: 'Q2 Demo'

    expect(rc.api_key).to eq p[:api_key]

    expect(rc.attributes['api_key']).not_to eq p[:api_key]
  end

  # Tests for issue #1621: a blank or undecryptable stored API password is detected
  describe '#api_password_problem' do
    it 'is api_password_blank when no API key is stored' do
      rc = Redcap::ProjectAdmin.active.first
      rc.update_columns(api_key: nil)

      expect(rc.reload.api_password_problem).to eq :api_password_blank
    end

    it 'is api_password_invalid when the stored key cannot be decrypted' do
      rc = Redcap::ProjectAdmin.active.first
      rc.update_columns(api_key: 'not-an-encrypted-value')

      expect(rc.reload.api_password_problem).to eq :api_password_invalid
    end

    it 'is nil when the stored key is usable' do
      rc = Redcap::ProjectAdmin.active.first

      expect(rc.reload.api_password_problem).to be_nil
    end
  end

  it 'empties the api_key when a record is disabled' do
    rc = Redcap::ProjectAdmin.active.first
    expect(rc.api_key).to be_present

    res = rc.update(current_admin: @admin, disabled: true)
    expect(res).to be true

    # Force a reload
    rc = Redcap::ProjectAdmin.find(rc.id)
    expect(rc.api_key).to be_nil
  end

  it 'gets the project info for display' do
    rc = Redcap::ProjectAdmin.active.first
    rc.current_admin = @admin
    pi = rc.captured_project_info
    expect(pi).to be_a Hash
    expect(pi[:project_title]).to eq rc[:name]
  end

  # NOTE: captured project info is handled within a job, so in reality will not return immediately
  it 'stores the project info for future reference' do
    rc = Redcap::ProjectAdmin.active.first
    rc.current_admin = @admin
    expect(rc.captured_project_info).to eq rc.api_client.project
  end

  # Tests for issue #1405: Redcap pull status should describe setup and active
  # storage stages without overwriting a final or failed status.
  describe '#update_status_for_storage_stage' do
    it 'updates status for mapped active storage stages' do
      rc = Redcap::ProjectAdmin.active.first
      rc.update_columns(status: 'previous status')

      {
        'retrieve' => :retrieving_records,
        'validate' => :validating_records,
        'store' => :storing_records,
        'disable_deleted_records' => :checking_deleted_records,
        'skipped (from cache)' => :records_unchanged_since_last_pull
      }.each do |stage, status_key|
        rc.update_status_for_storage_stage(stage)

        expect(rc.reload.status).to eq Redcap::ProjectAdmin::Statuses[status_key]
      end
    end

    it 'does not update status for complete, failed, or unknown stages' do
      rc = Redcap::ProjectAdmin.active.first
      rc.update_columns(status: 'previous status')

      ['store complete', 'disable_deleted_records complete', 'validate (failed)', 'unknown'].each do |stage|
        rc.update_status_for_storage_stage(stage)

        expect(rc.reload.status).to eq 'previous status'
      end
    end
  end

  it 'creates a filestore container for file fields and project XML dump' do
    rc = Redcap::ProjectAdmin.active.first
    rc.current_admin = @admin

    expect(@user.app_type_id).not_to be_nil
    expect(rc.file_store).to be_a NfsStore::Manage::Container
  end

  it 'dumps the full project XML to the filestore container' do
    change_setting('AllowDynamicMigrations', false)

    mock_file_field_requests
    rc = Redcap::ProjectAdmin.active.first
    rc.current_admin = @admin
    rc.dynamic_model_table = 'test.test_file_field_sf_recs'
    rc.server_url = server_url('file_field')
    rc.records_request_options.exportSurveyFields = true
    rc.data_options.run_jobs_as_user = @user.email
    puts "Project Name: #{rc.name}"
    rc.save
    expect(rc.job_user).to eq @user
    expect(rc.job_app_type).to eq @user.app_type

    rc.dump_archive

    expect(rc.file_store.stored_files.where(path: 'test.test_file_field_sf_recs/project').count).not_to eq 0
  end

  it 'queues a project definition dump without project data', queue_adapter_test: true do
    rc = Redcap::ProjectAdmin.active.first
    rc.current_admin = @admin

    expect do
      rc.dump_archive(definition_only: true)
    end.to have_enqueued_job(Redcap::CaptureProjectArchiveJob).with(rc, definition_only: true)
  end

  it 'allows full and definition-only archive jobs to be queued independently', queue_adapter_test: true do
    rc = Redcap::ProjectAdmin.active.first
    rc.current_admin = @admin
    allow(Redcap::CaptureProjectArchiveJob).to receive(:perform_later)
    jobs = double('archive jobs')
    where_proxy = double('archive jobs filtered by project')
    allow(Redcap::ProjectAdmin).to receive(:existing_jobs).and_return(jobs)
    allow(jobs).to receive(:where).and_return(where_proxy)
    allow(jobs).to receive(:where).with('handler LIKE ?', '%definition_only: true%').and_return([])
    allow(where_proxy).to receive(:not).with('handler LIKE ?', '%definition_only: true%').and_return([])

    rc.dump_archive
    rc.dump_archive(definition_only: true)

    expect(Redcap::CaptureProjectArchiveJob).to have_received(:perform_later).twice
  end

  it 'stores a project definition in a separate filestore path' do
    change_setting('AllowDynamicMigrations', false)

    mock_file_field_requests
    stub_request_project_xml(server_url('file_field'), @project[:api_key], definition_only: true)
    rc = Redcap::ProjectAdmin.active.first
    rc.current_admin = @admin
    rc.dynamic_model_table = 'test.test_file_field_sf_recs'
    rc.server_url = server_url('file_field')
    rc.data_options.run_jobs_as_user = @user.email
    rc.save!

    rc.dump_archive(definition_only: true)

    definition_files = rc.file_store.stored_files.where(path: 'test.test_file_field_sf_recs/project-definition')
    expect(definition_files.map(&:file_name).join).to match(/\Adefinition-.*\.xml\z/)
  end

  describe 'failed project detection' do
    it 'identifies projects with scheduled_run_failed status as failed' do
      rc = Redcap::ProjectAdmin.active.first
      rc.current_admin = @admin
      rc.frequency = '1 hour'
      rc.transfer_mode = 'scheduled'
      rc.save!

      # Update status after save to avoid callback overwriting it
      rc.update_columns(status: Redcap::ProjectAdmin::Statuses[:scheduled_run_failed])
      rc.reload

      expect(rc.failed?).to be true
    end

    it 'identifies projects with manual_run_failed status as failed' do
      rc = Redcap::ProjectAdmin.active.first
      rc.current_admin = @admin
      rc.frequency = '1 hour'
      rc.transfer_mode = 'scheduled'
      rc.save!

      rc.update_columns(status: Redcap::ProjectAdmin::Statuses[:manual_run_failed])
      rc.reload

      expect(rc.failed?).to be true
    end

    it 'identifies projects with request_failed status as failed' do
      rc = Redcap::ProjectAdmin.active.first
      rc.current_admin = @admin
      rc.frequency = '1 hour'
      rc.transfer_mode = 'scheduled'
      rc.save!

      rc.update_columns(status: Redcap::ProjectAdmin::Statuses[:request_failed])
      rc.reload

      expect(rc.failed?).to be true
    end

    it 'does not identify projects without frequency as failed even with failed status' do
      rc = Redcap::ProjectAdmin.active.first
      rc.current_admin = @admin
      rc.frequency = nil
      rc.save!

      rc.update_columns(status: Redcap::ProjectAdmin::Statuses[:scheduled_run_failed])
      rc.reload

      expect(rc.failed?).to be false
    end

    it 'does not identify projects with successful status as failed' do
      rc = Redcap::ProjectAdmin.active.first
      rc.current_admin = @admin
      rc.frequency = '1 hour'
      rc.transfer_mode = 'scheduled'
      rc.save!

      rc.update_columns(status: Redcap::ProjectAdmin::Statuses[:scheduled_run_successful])
      rc.reload

      expect(rc.failed?).to be false
    end

    it 'does not identify projects with a "completed with errors" status as failed' do
      rc = Redcap::ProjectAdmin.active.first
      rc.current_admin = @admin
      rc.frequency = '1 hour'
      rc.transfer_mode = 'scheduled'
      rc.save!

      rc.update_columns(status: Redcap::ProjectAdmin::Statuses[:scheduled_run_completed_with_errors])
      rc.reload

      expect(rc.failed?).to be false
      expect(rc.completed_with_errors?).to be true
    end

    it 'selects the manual/scheduled successful or completed_with_errors status key based on errors_present' do
      expect(Redcap::ProjectAdmin.completed_status(errors_present: false, is_manual_pull: true))
        .to eq(:manual_run_successful)
      expect(Redcap::ProjectAdmin.completed_status(errors_present: true, is_manual_pull: true))
        .to eq(:manual_run_completed_with_errors)
      expect(Redcap::ProjectAdmin.completed_status(errors_present: false, is_manual_pull: false))
        .to eq(:scheduled_run_successful)
      expect(Redcap::ProjectAdmin.completed_status(errors_present: true, is_manual_pull: false))
        .to eq(:scheduled_run_completed_with_errors)
    end

    it 'returns the failed_at timestamp' do
      rc = Redcap::ProjectAdmin.active.first
      rc.current_admin = @admin
      rc.frequency = '1 hour'
      rc.transfer_mode = 'scheduled'
      rc.save!

      rc.update_columns(status: Redcap::ProjectAdmin::Statuses[:scheduled_run_failed])
      rc.reload

      expect(rc.failed_at).to be_present
      expect(rc.failed_at).to be_a(Time)
    end

    it 'finds all failed scheduled projects' do
      # Set up some failed projects
      rc1 = Redcap::ProjectAdmin.active.first
      rc1.current_admin = @admin
      rc1.frequency = '1 hour'
      rc1.transfer_mode = 'scheduled'
      rc1.save!
      rc1.update_columns(status: Redcap::ProjectAdmin::Statuses[:scheduled_run_failed])

      rc2 = Redcap::ProjectAdmin.active.second
      rc2.current_admin = @admin
      rc2.frequency = '30 minutes'
      rc2.transfer_mode = 'scheduled'
      rc2.save!
      rc2.update_columns(status: Redcap::ProjectAdmin::Statuses[:manual_run_failed])

      failed_projects = Redcap::ProjectAdmin.failed_scheduled_projects
      expect(failed_projects.count).to be >= 2
      expect(failed_projects).to include(rc1)
      expect(failed_projects).to include(rc2)
    end

    it 'detects if any failed scheduled projects exist' do
      # Initially, no failures - update all to successful
      Redcap::ProjectAdmin.active.each do |rc|
        rc.update_columns(status: Redcap::ProjectAdmin::Statuses[:scheduled_run_successful])
      end
      expect(Redcap::ProjectAdmin.any_failed_scheduled_projects?).to be false

      # Create a failure
      rc = Redcap::ProjectAdmin.active.first
      rc.current_admin = @admin
      rc.frequency = '1 hour'
      rc.transfer_mode = 'scheduled'
      rc.save!
      rc.update_columns(status: Redcap::ProjectAdmin::Statuses[:scheduled_run_failed])

      expect(Redcap::ProjectAdmin.any_failed_scheduled_projects?).to be true
    end
  end

  describe '.preferred_active' do
    it 'prefers the most recent non-never project among matching table names' do
      matching = Redcap::ProjectAdmin.active.order(:id).limit(3).to_a
      expect(matching.length).to eq 3

      table_names = ['pref_table', 'redcap_test.pref_table']
      matching[0].update_columns(dynamic_model_table: table_names[0], frequency: 'never')
      matching[1].update_columns(dynamic_model_table: table_names[1], frequency: '15 minutes')
      matching[2].update_columns(dynamic_model_table: table_names[0], frequency: '1 hour')

      result = Redcap::ProjectAdmin.preferred_active(table_names)
      expect(result).to be_present
      expect(result.id).to eq matching[2].id
    end

    it 'falls back to the most recent match when all candidates are frequency never' do
      matching = Redcap::ProjectAdmin.active.order(:id).limit(2).to_a
      expect(matching.length).to eq 2

      table_name = 'redcap_test.all_never_table'
      matching[0].update_columns(dynamic_model_table: table_name, frequency: 'never')
      matching[1].update_columns(dynamic_model_table: table_name, frequency: 'never')

      result = Redcap::ProjectAdmin.preferred_active(table_name)
      expect(result).to be_present
      expect(result.id).to eq matching[1].id
    end

    it 'returns nil when no active project matches' do
      result = Redcap::ProjectAdmin.preferred_active(['missing_table', 'redcap_test.missing_table'])
      expect(result).to be_nil
    end
  end

  describe 'transfer mode "none" enforcement' do
    it 'sets frequency to nil when transfer_mode is set to "none"' do
      rc = Redcap::ProjectAdmin.active.first
      rc.current_admin = @admin
      rc.frequency = '1 hour'
      rc.transfer_mode = 'none'
      rc.save!

      expect(rc.frequency).to be_nil
    end

    it 'sets frequency to nil when transfer_mode changes to "none"' do
      rc = Redcap::ProjectAdmin.active.first
      rc.current_admin = @admin
      rc.frequency = '30 minutes'
      rc.transfer_mode = 'scheduled'
      rc.save!

      expect(rc.frequency).to eq '30 minutes'

      rc.transfer_mode = 'none'
      rc.save!

      expect(rc.frequency).to be_nil
    end

    it 'does not clear frequency when transfer_mode is "scheduled"' do
      rc = Redcap::ProjectAdmin.active.first
      rc.current_admin = @admin
      rc.frequency = '1 hour'
      rc.transfer_mode = 'scheduled'
      rc.save!

      expect(rc.frequency).to eq '1 hour'
    end

    it 'does not clear frequency when transfer_mode is "manual"' do
      rc = Redcap::ProjectAdmin.active.first
      rc.current_admin = @admin
      rc.frequency = '2 hours'
      rc.transfer_mode = 'manual'
      rc.save!

      expect(rc.frequency).to eq '2 hours'
    end

    it 'identifies transfer_mode_none? correctly' do
      rc = Redcap::ProjectAdmin.active.first
      rc.current_admin = @admin
      rc.transfer_mode = 'none'
      rc.save!

      expect(rc.transfer_mode_none?).to be true
    end

    it 'identifies transfer_mode_none? as false for other modes' do
      rc = Redcap::ProjectAdmin.active.first
      rc.current_admin = @admin
      rc.transfer_mode = 'scheduled'
      rc.save!

      expect(rc.transfer_mode_none?).to be false

      rc.transfer_mode = 'manual'
      rc.save!

      expect(rc.transfer_mode_none?).to be false
    end

    it 'clears frequency immediately on update to none' do
      rc = Redcap::ProjectAdmin.active.first
      rc.current_admin = @admin
      rc.update!(frequency: '1 hour', transfer_mode: 'scheduled')
      expect(rc.frequency).to eq '1 hour'

      rc.update!(transfer_mode: 'none')
      expect(rc.frequency).to be_nil

      # Verify it persisted
      rc.reload
      expect(rc.frequency).to be_nil
    end
  end

  # Tests for issue #1043: Admin Redcap projects - fails to create new project
  # when admin's matching user is in a non-ref-data app type.
  # The file store container creation should succeed regardless of the admin's
  # current app type, because admin containers use admin_master and the admin NFS role.
  describe 'creating project admin in non-ref-data app type' do
    it 'creates a project and file store container when user is in a different app type' do
      # Ensure all existing projects are disabled so we can create duplicates
      Redcap::ProjectAdmin.update_all(disabled: true)

      # Create a brand new app type with no container access configured
      other_app_type = Admin::AppType.create!(name: "test-no-containers-#{rand(1000)}",
                                              label: 'Test No Containers',
                                              current_admin: @admin)

      # Switch user to the new app type
      enable_user_app_access(other_app_type, @user)
      @user.app_type = other_app_type
      @user.save!
      expect(@user.app_type_id).to eq other_app_type.id

      # Add the admin NFS role for this app type (roles are per-app-type)
      add_user_to_role Settings.admin_nfs_role, for_user: @user
      @user.clear_role_names!
      expect(@user.role_names).to include(Settings.admin_nfs_role)

      # Verify user does NOT have container create access in the new app type
      @user.clear_has_access_to!
      has_container_access = @user.has_access_to?(:create, :table, 'nfs_store__manage__containers',
                                                  force_reset: true)
      expect(has_container_access).to be_falsey

      # Reset admin's memoized matching_user so it picks up the user's current
      # app type (simulates production where the admin's user is freshly loaded)
      @admin.instance_variable_set(:@matching_user, nil)
      expect(@admin.matching_user.app_type_id).to eq other_app_type.id

      p = @projects.first

      # This should NOT raise "This item can not be created" error
      pa = Redcap::ProjectAdmin.create!(
        current_admin: @admin,
        study: Redcap::RedcapSupport::DefaultStudy,
        name: p[:name],
        api_key: p[:api_key],
        server_url: p[:server_url]
      )

      expect(pa).to be_persisted
      expect(pa.file_store).to be_a(NfsStore::Manage::Container)
    end
  end

  # Tests for issue #1260 - allow an admin to remove a REDCap user from a
  # project directly from the project admin "users" panel, running the
  # actual removal in a background job.
  describe '#remove_project_user' do
    it 'delegates to Redcap::ProjectUsers#request_remove_user' do
      rc = Redcap::ProjectAdmin.active.first
      rc.current_admin = @admin

      fake_pu = instance_double(Redcap::ProjectUsers)
      allow(Redcap::ProjectUsers).to receive(:new).with(rc).and_return(fake_pu)
      expect(fake_pu).to receive(:request_remove_user).with('d20')

      rc.remove_project_user('d20')
    end
  end

  # Tests for issue #1403: REDCap Data Entry Trigger endpoint support.
  # Covers the internal_project_token generated for each project (used to protect the
  # Data Entry Trigger endpoint from misuse) and the project_id/server_url lookup used
  # by that endpoint to identify the matching project.
  describe '#internal_project_token' do
    it 'is blank until first accessed' do
      rc = Redcap::ProjectAdmin.active.first
      expect(rc.data_options.internal_project_token).to be_blank
    end

    it 'is generated and persisted the first time it is accessed' do
      rc = Redcap::ProjectAdmin.active.first
      token = rc.internal_project_token
      expect(token).to be_present
      expect(token.length).to be >= 32

      rc = Redcap::ProjectAdmin.find(rc.id)
      expect(rc.data_options.internal_project_token).to eq token
    end

    it 'is not regenerated on subsequent accesses' do
      rc = Redcap::ProjectAdmin.active.first
      original_token = rc.internal_project_token

      rc = Redcap::ProjectAdmin.find(rc.id)
      expect(rc.internal_project_token).to eq original_token
    end

    it 'does not disturb other unsaved data_options changes made after it is generated' do
      rc = Redcap::ProjectAdmin.active.first
      rc.internal_project_token

      rc.current_admin = @admin
      rc.data_options.export_only_updated_records = 'manual'
      rc.save!

      rc = Redcap::ProjectAdmin.find(rc.id)
      expect(rc.data_options.export_only_updated_records).to eq 'manual'
    end

    it 'generates distinct tokens for different projects' do
      projects = Redcap::ProjectAdmin.active.limit(2).to_a
      expect(projects.length).to eq 2
      expect(projects[0].internal_project_token).not_to eq projects[1].internal_project_token
    end

    it 'does not mutate captured_project_info in place when read beforehand' do
      # Regression test: #captured_project_info used to mutate the JSONB attribute's Hash in
      # place (via #symbolize_keys!), falsely marking it "changed" after a mere read.
      rc = Redcap::ProjectAdmin.active.first
      rc.update_columns(captured_project_info: { 'project_id' => '123' })

      rc.captured_project_info
      expect(rc.has_changes_to_save?).to be false

      expect { rc.internal_project_token }.not_to raise_error
    end
  end

  describe '#matches_internal_project_token?' do
    let(:rc) { Redcap::ProjectAdmin.active.first }

    it 'returns true for the exact configured token' do
      token = rc.internal_project_token
      expect(rc.matches_internal_project_token?(token)).to be true
    end

    it 'returns false for an incorrect token' do
      expect(rc.matches_internal_project_token?('not-the-right-token')).to be false
    end

    it 'returns false when no token is supplied' do
      expect(rc.matches_internal_project_token?(nil)).to be false
      expect(rc.matches_internal_project_token?('')).to be false
    end

    it 'returns false when the project has no configured token' do
      rc.data_options.internal_project_token = nil
      expect(rc.matches_internal_project_token?('anything')).to be false
    end
  end

  describe '.find_active_by_redcap_project' do
    let(:captured_project_id) { 88_888 }

    before do
      @project_admin = Redcap::ProjectAdmin.active.first
      @project_admin.update_columns(captured_project_info: { 'project_id' => captured_project_id })
    end

    it 'finds the project via an exact server_url match' do
      result = Redcap::ProjectAdmin.find_active_by_redcap_project(captured_project_id.to_s, @project_admin.server_url)
      expect(result&.id).to eq @project_admin.id
    end

    it 'finds the project via protocol+host match when the path differs' do
      uri = URI.parse(@project_admin.server_url)
      alt_url = "#{uri.scheme}://#{uri.host}/different/path/"

      result = Redcap::ProjectAdmin.find_active_by_redcap_project(captured_project_id.to_s, alt_url)
      expect(result&.id).to eq @project_admin.id
    end

    it 'returns nil when no project matches' do
      result = Redcap::ProjectAdmin.find_active_by_redcap_project(captured_project_id.to_s,
                                                                  'https://no-match.example.com/api/')
      expect(result).to be_nil
    end

    it 'returns nil (not raise) for a malformed server_url' do
      expect do
        result = Redcap::ProjectAdmin.find_active_by_redcap_project(captured_project_id.to_s, 'not a valid url %%')
        expect(result).to be_nil
      end.not_to raise_error
    end
  end

  describe '.find_active_by_internal_project_token' do
    it 'finds the project matching the given token' do
      rc = Redcap::ProjectAdmin.active.first
      token = rc.internal_project_token

      result = Redcap::ProjectAdmin.find_active_by_internal_project_token(token)
      expect(result&.id).to eq rc.id
    end

    it 'returns nil for an unknown token' do
      expect(Redcap::ProjectAdmin.find_active_by_internal_project_token('not-a-real-token')).to be_nil
    end

    it 'returns nil (without querying) for a blank token' do
      expect(Redcap::ProjectAdmin).not_to receive(:active)
      expect(Redcap::ProjectAdmin.find_active_by_internal_project_token(nil)).to be_nil
      expect(Redcap::ProjectAdmin.find_active_by_internal_project_token('')).to be_nil
    end
  end
end

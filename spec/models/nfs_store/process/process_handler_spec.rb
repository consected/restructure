# frozen_string_literal: true

# These tests verify that NFS processing retains the effective app type on a
# container file user for later pipeline jobs without changing the saved user.
require 'rails_helper'
require 'securerandom'

RSpec.describe NfsStore::Process::ProcessHandler, type: :model do
  include PlayerContactSupport
  include ModelSupport
  include NfsStoreSupport
  include DicomSupport
  include ActiveJob::TestHelper

  def default_role
    'file1'
  end

  def set_user_to_non_default_app_type
    app_type = create_app_type name: 'apptype_test_nfs_job_next', label: 'apptype_test_nfs_job_next'
    enable_user_app_access app_type.name, @user
    @user.update!(app_type_id: app_type.id, current_admin: @admin)
    app_type
  end

  def perform_deidentify_and_capture_next_job_args(stored_file, in_app_type_id)
    next_job_args = nil
    allow(NfsStore::Process::DicomMetadataJob).to receive(:perform_later).and_wrap_original do |perform_later, *args|
      next_job_args = args
      perform_later.call(*args)
    end

    NfsStore::Process::DicomDeidentifyJob.perform_now(
      stored_file,
      in_app_type_id,
      @activity_log,
      use_pipeline: { user_file_actions: 're_identify' }
    )
    next_job_args
  end

  before :example do
    @other_users = []
    @other_users << create_user.first
    @other_users << create_user.first
    @other_users << create_user.first

    setup_nfs_store
    setup_deidentifier
    setup_container_and_al
    setup_default_filters
  end

  it 'can access the underlying activity log to get the pipeline definition' do
    al = @activity_log
    expect(al).to be_a nfs_al_class
    expect(al.resource_name).to eq nfs_al_step_rn(:step_1)
    expect(al.extra_log_type_config.nfs_store).to be_a Hash

    pl = al.extra_log_type_config.nfs_store[:pipeline]
    expect(pl).to be_a Array

    expect(pl[-2].first.first).to eq :dicom_deidentify
    pli = pl[-2].first.last

    expect(pli[0]).to be_a Hash
    expect(pli[0].first.first).to eq :file_filters
    expect(pli[0].first.last).to be_a Array
    expect(pli[0][:set_tags]).to be_a Hash
  end

  it 'defines a custom pipeline' do
    dicom_content = File.read Rails.root.join('spec', 'fixtures', 'files', 'dicom', 'dicom1.dcm')
    ul = upload_file 'dicom1.dcm', dicom_content
    sf = ul.stored_file

    expect(sf.container.parent_item).to be_a nfs_al_class

    ph = NfsStore::Process::ProcessHandler.new sf

    expect(ph.job_list).to eq %i[mount_archive index_files dicom_deidentify dicom_metadata]
  end

  it 'runs a single job outside of the pipeline' do
    f = 'make_copy.dcm'
    expect(@container.stored_files.where(file_name: f).first).to be nil

    dicom_content = File.read(dicom_file_path(f))
    @make_copy_file = upload_file(f, dicom_content)

    ul = @make_copy_file
    sf = ul.stored_file
    sf.current_user = @user

    name = 'index_files'
    NfsStore::Process::ProcessHandler.new(sf, do_not_run_job_after: true).run(name)

    expect(sf.last_process_name_run.to_s).to eq name
  end

  it 'runs a single job that fails and is handled appropriately' do
    f = 'bad.dcm'
    expect(@container.stored_files.where(file_name: f).first).to be nil

    dicom_content = File.read(dicom_file_path(f))
    bad_file = upload_file(f, dicom_content)

    ul = bad_file
    sf = ul.stored_file
    sf.current_user = @user

    name = 'test_failure'

    expect do
      NfsStore::Process::ProcessHandler.new(sf, do_not_run_job_after: true).run(name)
    end.to raise_error 'forced failure'

    sf = NfsStore::Manage::StoredFile.find sf.id
    expect(sf.last_process_name_run.to_s).to eq "failed: #{name}"
  end

  it 'runs user_file_actions pipeline' do
    f = '000000.dcm'
    dicom_content = File.read(dicom_file_path(f))
    ul = upload_file(f, dicom_content)
    sf = ul.stored_file
    sf.current_user = @user
    al = sf.container.parent_item
    expect(al).to be_a nfs_al_class
    expect(al.extra_log_type_config.nfs_store).to be_a Hash

    ph = NfsStore::Process::ProcessHandler.new(sf, use_pipeline: { user_file_actions: 're_identify' })
    expect(ph.job_list).to eq %i[dicom_deidentify dicom_metadata]
    ph.run_all

    # Force reload of the file
    sf = sf.class.find(sf.id)
    sf.current_user = @user

    expect(sf.file_metadata["Patient's Name"]).to eq sf.master_id.to_s
    expect(sf.file_metadata['Patient ID']).to eq sf.master.player_contacts.first.data
  end

  it 'runs user_file_actions pipeline with multiple files' do
    sfs = []
    f = '000001.dcm'
    dicom_content = File.read(dicom_file_path(f))
    ul = upload_file(f, dicom_content)
    sf = ul.stored_file
    sf.current_user = @user
    sfs << sf

    f = '000002.dcm'
    dicom_content = File.read(dicom_file_path(f))
    ul = upload_file(f, dicom_content)
    sf = ul.stored_file
    sf.current_user = @user
    sfs << sf

    ph = NfsStore::Process::ProcessHandler.new(sfs, use_pipeline: { user_file_actions: 're_identify' })
    expect(ph.job_list).to eq %i[dicom_deidentify dicom_metadata]
    ph.run_all

    # Force reload of the file
    sf = sfs[0]
    sf = sf.class.find(sf.id)
    expect(sf.file_metadata["Patient's Name"]).to eq sf.master_id.to_s
    expect(sf.file_metadata['Patient ID']).to eq sf.master.player_contacts.first.data

    sf = sfs[1]
    sf = sf.class.find(sf.id)
    expect(sf.file_metadata["Patient's Name"]).to eq sf.master_id.to_s
    expect(sf.file_metadata['Patient ID']).to eq sf.master.player_contacts.first.data
  end

  it 'runs user_file_actions pipeline named reidentify with multiple files' do
    create_filter('.*', role_name: nil, user: @user, resource_name: @activity_log.resource_name)

    sfs = []
    f = '000003.dcm'
    dicom_content = File.read(dicom_file_path(f))
    ul = upload_file(f, dicom_content)
    sf = ul.stored_file
    sf.current_user = @user
    sfs << sf

    f = '000004.dcm'
    dicom_content = File.read(dicom_file_path(f))
    ul = upload_file(f, dicom_content)
    sf = ul.stored_file
    sf.current_user = @user
    sfs << sf

    rets = sfs.map do |h|
      {
        id: h['id'].to_i,
        container_id: @container.id,
        retrieval_type: :stored_file,
        activity_log_type: @activity_log.extra_log_type,
        activity_log_id: @activity_log.id
      }
    end

    ufa = NfsStore::UserFileAction.new container_id: sf.container.id, multiple_items: true, activity_log: @activity_log, current_user: @user

    expect do
      ufa.perform_action(rets, 'reidentify_copy')
    end.to raise_error FsException::NoAccess

    setup_access 'user_file_actions', resource_type: :general, user: @user, access: :read

    expect(@user.has_access_to?(:read, :general, :user_file_actions)).to be_truthy
    expect(@user.can?(:user_file_actions))

    # Create a new request to reflect the new access controls
    ufa = NfsStore::UserFileAction.new container_id: sf.container.id, multiple_items: true, activity_log: @activity_log, current_user: @user

    items = ufa.perform_action(rets, 'reidentify_copy')
    expect(items.length).to eq 2

    # The originals should be unchanged
    sfs.each do |sf1|
      sf1 = sf1.class.find(sf1.id)
      sf1.current_user = @user
      expect(sf1.file_metadata["Patient's Name"]).to eq 'new value'
      expect(sf1.file_metadata['Patient ID']).to eq 'another tagval'
    end

    # The copies should have the new location and values
    sfs1 = @container.stored_files.where(path: 'copy-location')
    expect(sfs.count).to eq 2
    sfs1.each do |sf1|
      expect(sf1.file_metadata["Patient's Name"]).to eq sf.master_id.to_s
      expect(sf1.file_metadata['Patient ID']).to eq sf.master.player_contacts.first.data
      expect(sf1.path).to eq 'copy-location'
    end
  end

  it 'runs user_file_actions pipeline with multiple files defined by a filter' do
    sfs = []
    f = '000001.dcm'
    dicom_content = File.read(dicom_file_path(f))
    ul = upload_file(f, dicom_content)
    sf = ul.stored_file
    sf.current_user = @user
    sfs << sf

    # This file is not included in the filter
    f = '000002.dcm'
    dicom_content = File.read(dicom_file_path(f))
    ul = upload_file(f, dicom_content)
    sf = ul.stored_file
    sf.current_user = @user
    sfs << sf

    f = '000003.dcm'
    dicom_content = File.read(dicom_file_path(f))
    ul = upload_file(f, dicom_content)
    sf = ul.stored_file
    sf.current_user = @user
    sfs << sf

    f = '000004.dcm'
    dicom_content = File.read(dicom_file_path(f))
    ul = upload_file(f, dicom_content)
    sf = ul.stored_file
    sf.current_user = @user
    sfs << sf

    ph = NfsStore::Process::ProcessHandler.new(sfs, use_pipeline: { user_file_actions: 're_identify_filtered_set' })
    expect(ph.job_list).to eq %i[dicom_deidentify dicom_metadata]
    ph.run_all

    sfs1 = @container.stored_files.where(path: 'filtered-set-location')
    expect(sfs1.count).to eq 2

    # Force reload of the file
    sf = sfs1[0]
    sf = sf.class.find(sf.id)
    expect(sf.file_metadata["Patient's Name"]).to eq "set1-#{sf.master_id}"
    expect(sf.file_metadata['Patient ID']).to eq "set1-#{sf.master.player_contacts.first.data}"

    sf = sfs1[1]
    sf = sf.class.find(sf.id)
    expect(sf.file_metadata["Patient's Name"]).to eq "set1-#{sf.master_id}"
    expect(sf.file_metadata['Patient ID']).to eq "set1-#{sf.master.player_contacts.first.data}"

    sfs1 = @container.stored_files.where(path: 'filtered-set-location-2')
    expect(sfs1.count).to eq 2

    # Force reload of the file
    sf = sfs1[0]
    sf = sf.class.find(sf.id)
    expect(sf.file_metadata["Patient's Name"]).to eq "set2-#{sf.master_id}"
    expect(sf.file_metadata['Patient ID']).to eq "set2-#{sf.master.player_contacts.first.data}"

    sf = sfs1[1]
    sf = sf.class.find(sf.id)
    expect(sf.file_metadata["Patient's Name"]).to eq "set2-#{sf.master_id}"
    expect(sf.file_metadata['Patient ID']).to eq "set2-#{sf.master.player_contacts.first.data}"
  end

  # Tests for Issue #1204: When an active user with no nfs_store group roles
  # creates a file (e.g. via e-signature), subsequent background jobs should fall
  # back to the batch user rather than failing with a permission denied error.
  describe '.setup_container_file_current_user - Issue1204' do
    context 'when the container file user is active but has no nfs_store group roles' do
      let(:no_role_user) { create_user.first }

      before do
        # Upload a file to create a real stored file owned by @user
        @ul = upload_file('test-no-role.txt')
        @stored_file = @ul.stored_file
        # Reload the stored file to get a clean instance without memoized state
        @stored_file = NfsStore::Manage::StoredFile.find(@stored_file.id)

        # Reassign the stored file to no_role_user to simulate the e-signature scenario:
        # a user who can view files via an activity log but has no nfs_store group roles
        @stored_file.update_column(:user_id, no_role_user.id)

        # Ensure no_role_user is set to the correct app type for the role check
        no_role_user.update!(app_type_id: @app_type.id)
      end

      it 'falls back to the batch user when the active user has no nfs_store group roles - Issue1204' do
        result_user = NfsStore::Process::ProcessHandler.setup_container_file_current_user(
          @stored_file,
          @app_type.id
        )

        expect(result_user).to eq(User.batch_user),
                               "Expected batch user but got #{result_user&.email} (id: #{result_user&.id})"
      end

      it 'sets the container file current_user to the batch user - Issue1204' do
        NfsStore::Process::ProcessHandler.setup_container_file_current_user(
          @stored_file,
          @app_type.id
        )

        expect(@stored_file.current_user).to eq(User.batch_user)
      end

      it 'sets a current_role_name on the container file when falling back to batch user - Issue1204' do
        NfsStore::Process::ProcessHandler.setup_container_file_current_user(
          @stored_file,
          @app_type.id
        )

        expect(@stored_file.current_role_name).not_to be_nil
      end
    end

    context 'when neither the original user nor the batch user have nfs_store group roles' do
      let(:no_role_user) { create_user.first }

      before do
        @ul = upload_file('test-no-role-raise.txt')
        @stored_file = @ul.stored_file
        @stored_file = NfsStore::Manage::StoredFile.find(@stored_file.id)
        @stored_file.update_column(:user_id, no_role_user.id)
        no_role_user.update!(app_type_id: @app_type.id)

        # Remove nfs_store group roles from the batch user for this app type
        batch_user = User.use_batch_user(@app_type.id)
        batch_user.user_roles.where("role_name LIKE 'nfs_store group %'").each do |ur|
          ur.update!(disabled: true, current_admin: @admin)
        end
      end

      after do
        # Restore batch user nfs_store roles so other tests are unaffected
        batch_user = User.use_batch_user(@app_type.id)
        batch_user.user_roles.where("role_name LIKE 'nfs_store group %'").each do |ur|
          ur.update!(disabled: false, current_admin: @admin)
        end
      end

      it 'raises FsException::Action when neither user has nfs_store group roles - Issue1204' do
        expect do
          NfsStore::Process::ProcessHandler.setup_container_file_current_user(
            @stored_file,
            @app_type.id
          )
        end.to raise_error(FsException::Action, /does not have an nfs_store group role/)
      end
    end

    context 'when the container file user has nfs_store group roles' do
      it 'does not replace the user with the batch user - Issue1204' do
        ul = upload_file('test-has-role.txt')
        stored_file = ul.stored_file
        stored_file = NfsStore::Manage::StoredFile.find(stored_file.id)

        result_user = NfsStore::Process::ProcessHandler.setup_container_file_current_user(
          stored_file,
          @app_type.id
        )

        expect(result_user).to eq(@user),
                               "Expected original user but got #{result_user&.email} (id: #{result_user&.id})"
        expect(result_user).not_to eq(User.batch_user)
      end
    end
  end

  describe '#set_processing_flags / #clear_processing_flags' do
    it 'skips a file with no accessible retrieval_path instead of raising, and still flags others in the batch' do
      upload_file('inaccessible.txt', 'irrelevant')
      upload_file('accessible.txt', 'irrelevant')
      sf_inaccessible = @container.stored_files.find_by!(file_name: 'inaccessible.txt')
      sf_accessible = @container.stored_files.find_by!(file_name: 'accessible.txt')

      # Stand-in for a user with no role granting access to this particular file -
      # retrieval_path returns nil rather than raising.
      allow(sf_inaccessible).to receive(:retrieval_path).and_return(nil)

      handler = NfsStore::Process::ProcessHandler.new([sf_inaccessible, sf_accessible])
      flag_path_accessible = "#{sf_accessible.retrieval_path}.__processing__"

      expect { handler.set_processing_flags }.not_to raise_error
      expect(File.exist?(flag_path_accessible)).to be true

      expect { handler.clear_processing_flags }.not_to raise_error
      expect(File.exist?(flag_path_accessible)).to be false
    end
  end

  describe 'NFS job app type context' do
    it 'keeps the default app type on the container file user without changing the persisted user' do
      stored_file = upload_file('app-type-context.dcm', File.read(dicom_file_path('000001.dcm'))).stored_file
      app_type = set_user_to_non_default_app_type
      stored_file = stored_file.class.find(stored_file.id)
      persisted_app_type_id = User.find(@user.id).read_attribute(:app_type_id)

      job = NfsStore::Process::DicomDeidentifyJob.new
      result_user = job.setup_container_file_current_user(stored_file, app_type.id) { |user| user }

      expect(result_user).to eq(stored_file.current_user)
      default_app_type_id = NfsStore::Process::ProcessHandler.default_app_type_id
      expect(stored_file.current_user.app_type_id).to(
        eq(default_app_type_id),
        "Expected default app type id #{default_app_type_id}, got #{stored_file.current_user.app_type_id}"
      )
      expect(User.find(@user.id).read_attribute(:app_type_id)).to eq(persisted_app_type_id)
      expect(User.find(@user.id).app_type_id).to eq(app_type.id)

      returned_user_without_block = job.setup_container_file_current_user(stored_file, app_type.id)
      expect(returned_user_without_block).to eq(stored_file.current_user)
    end

    it 'passes the default app type to the next job after a real perform_now' do
      stored_file = upload_file('app-type-pipeline.dcm', File.read(dicom_file_path('000001.dcm'))).stored_file
      app_type = set_user_to_non_default_app_type
      stored_file = stored_file.class.find(stored_file.id)

      next_job_args = perform_deidentify_and_capture_next_job_args(stored_file, app_type.id)

      expect(next_job_args).to be_present, 'Expected the DICOM metadata job to be enqueued'
      expect(next_job_args[1]).to eq(NfsStore::Process::ProcessHandler.default_app_type_id),
                                  "Expected next job app type id #{NfsStore::Process::ProcessHandler.default_app_type_id}, " \
                                  "got #{next_job_args[1]}"
    end

    it 'passes the batch user app type to the next job when the file user is disabled' do
      stored_file = upload_file('disabled-app-type-pipeline.dcm', File.read(dicom_file_path('000001.dcm'))).stored_file
      set_user_to_non_default_app_type
      stored_file = stored_file.class.find(stored_file.id)
      @user.update!(disabled: true, current_admin: @admin)
      stored_file = stored_file.class.find(stored_file.id)
      in_app_type_id = @app_type.id

      next_job_args = perform_deidentify_and_capture_next_job_args(stored_file, in_app_type_id)

      expect(next_job_args).to be_present, 'Expected the DICOM metadata job to be enqueued'
      expect(next_job_args[1]).to eq(in_app_type_id)
    end
  end
end

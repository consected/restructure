# frozen_string_literal: true

require 'rails_helper'

# Tests the admin display of REDCap project status and frequency (issue #1621).
# A stored API password that is blank or cannot be decrypted is shown in place of the stored status.
# The admin index hides the status and frequency when transfer mode is 'none', without changing stored values.
RSpec.describe Redcap::ProjectAdminsHelper, type: :helper do
  include_context 'with redcap project admins'

  let(:rc) { Redcap::ProjectAdmin.active.first }

  describe '#project_admin_display_status' do
    it 'shows the password as blank when no API key is stored' do
      rc.update_columns(api_key: nil, status: Redcap::ProjectAdmin::Statuses[:scheduled_run_successful])

      expect(helper.project_admin_display_status(rc.reload)).to eq 'password is blank'
    end

    it 'shows the API password as invalid when the stored key cannot be decrypted' do
      rc.update_columns(api_key: 'not-an-encrypted-value')

      expect(helper.project_admin_display_status(rc.reload)).to eq 'API password invalid'
    end

    it 'shows the stored status when the API key is usable' do
      rc.update_columns(status: Redcap::ProjectAdmin::Statuses[:scheduled_run_successful])

      expect(helper.project_admin_display_status(rc.reload)).to eq 'scheduled run successful'
    end

    it 'shows the stored status for a disabled project without an API key' do
      rc.update_columns(disabled: true, api_key: nil, status: Redcap::ProjectAdmin::Statuses[:stopped_manually])

      expect(helper.project_admin_display_status(rc.reload)).to eq 'stopped manually'
    end
  end

  describe '#project_admin_index_status' do
    it 'hides the status when transfer mode is none' do
      rc.update_columns(transfer_mode: 'none', status: Redcap::ProjectAdmin::Statuses[:manual_run_successful])

      expect(helper.project_admin_index_status(rc.reload)).to be_nil
    end

    it 'shows the status as a badge when transfer mode is scheduled' do
      rc.update_columns(transfer_mode: 'scheduled', status: Redcap::ProjectAdmin::Statuses[:manual_run_successful])

      expect(helper.project_admin_index_status(rc.reload)).to include('label label-success', 'manual run successful')
    end
  end

  describe '#project_admin_index_frequency' do
    it 'hides a stored frequency when transfer mode is none, without changing the stored value' do
      rc.update_columns(transfer_mode: 'none', frequency: '1 hour')

      expect(helper.project_admin_index_frequency(rc.reload)).to be_nil
      expect(rc.read_attribute(:frequency)).to eq '1 hour'
    end
  end

  describe '#project_admin_status_badge_class' do
    it 'uses a danger badge for an API password problem' do
      expect(helper.project_admin_status_badge_class('password is blank')).to eq 'label-danger'
    end

    it 'uses a success badge for a successful pull' do
      expect(helper.project_admin_status_badge_class('manual run successful')).to eq 'label-success'
    end

    it 'uses a default badge for an unmapped status' do
      expect(helper.project_admin_status_badge_class('unmapped status')).to eq 'label-default'
    end
  end
end

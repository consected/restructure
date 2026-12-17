# frozen_string_literal: true

# Reproduces issue #1688: an external identifier created directly in a master record through the UI,
# with the field list `link,last_sent_at,last_sent_type,completed_at,access_code`, did not save a
# `completed_at` date and time. The saved record returned `completed_at: null`.
# The datetime combo field builds its hidden value from the date entry, which holds the user's
# locale date (for example 12/16/2026). That is not parsable as a date when saved, so the value was lost.
# This spec enters a date and time through the UI, with each time format preference, and checks that `completed_at` is
# saved as 2027-05-02 14:15 UTC and that a standalone `*_time` field (time-entry dropdown, here follow_up_time) is
# saved as 14:15, whichever time format the dropdown shows.
require 'rails_helper'
require './db/table_generators/external_identifiers_table'

EI_COMPLETED_NAME = 'test_completedat_eids'
EI_COMPLETED_ATTR = 'test_completedat_id'
EI_COMPLETED_FIELDS = 'link last_sent_at last_sent_type completed_at access_code follow_up_time'

describe 'external identifier completed_at datetime (issue 1688)', js: true, driver: $browser_driver do
  include ModelSupport
  include MasterSupport
  include FeatureSupport
  include ExternalIdentifierSupport

  before(:all) do
    change_setting('TwoFactorAuthDisabledForUser', true)
    SetupHelper.feature_setup

    @admin = create_admin(with_matching_user: true).first
    @user, @good_password = create_user
    @good_email = @user.email

    TableGenerators.external_identifiers_table(EI_COMPLETED_NAME, true, EI_COMPLETED_ATTR, skip_if_exists: true)
    columns = Admin::MigrationGenerator.table_column_names(EI_COMPLETED_NAME)
    ActiveRecord::Base.connection.execute(<<~SQL.squish) unless columns.include?('completed_at')
      ALTER TABLE #{EI_COMPLETED_NAME}
        ADD COLUMN link character varying,
        ADD COLUMN last_sent_at timestamp,
        ADD COLUMN last_sent_type character varying,
        ADD COLUMN completed_at timestamp,
        ADD COLUMN access_code character varying
    SQL
    ActiveRecord::Base.connection.execute(
      "ALTER TABLE #{EI_COMPLETED_NAME} ADD COLUMN IF NOT EXISTS follow_up_time time"
    )

    ExternalIdentifier.active.where(name: EI_COMPLETED_NAME).find_each { |e| e.disable!(@admin) }
    @external_identifier = ExternalIdentifier.create!(
      name: EI_COMPLETED_NAME,
      label: 'Completed 1688 EID',
      external_id_attribute: EI_COMPLETED_ATTR,
      extra_fields: EI_COMPLETED_FIELDS,
      min_id: 1,
      max_id: 99_999_999,
      disabled: false,
      current_admin: @admin
    )
    ExternalIdentifier.define_models
    Application.refresh_dynamic_defs
    Rails.application.routes_reloader.reload!

    setup_access EI_COMPLETED_NAME.to_sym, user: @user, app_type: @user.app_type, access: :create
    @master = create_master(@user)
  end

  before(:each) do
    login
  end

  def create_with_times(ext_id, completed_time:, follow_up_time:)
    visit "/masters/search?utf8=%E2%9C%93&nav_q_id=#{@master.id}"
    dismiss_modal
    finish_page_loading

    expand_master_record_and_tab(master_id: @master.id, tab_name: 'external ids')
    finish_page_loading

    all("#test-completedat-eids-#{@master.id}- .new-button-container a.btn").first.click

    within(find('input[name="_date__completed_at"]').ancestor('form')) do
      fill_in EI_COMPLETED_ATTR.delete_suffix('_id').humanize, with: ext_id
      fill_in '_date__completed_at', with: '05/02/2027'
      fill_in '_time__completed_at', with: completed_time
      find('input.time-entry[name$="[follow_up_time]"]').set(follow_up_time)
      click_on 'Save'
    end

    expect(page).to have_css('[data-model-data-type="external_identifier"]', wait: 10)
    @external_identifier.implementation_class.find_by(EI_COMPLETED_ATTR => ext_id)
  end

  def expect_saved(saved)
    expect(saved).not_to be_nil
    expect(saved.completed_at).to eq Time.utc(2027, 5, 2, 14, 15, 0)
    expect(saved.follow_up_time.strftime('%H:%M')).to eq '14:15'
  end

  it 'saves date and time fields entered with the am/pm time format preference' do
    @user.user_preference.update_columns(time_format: 'hh:mm am/pm')
    expect_saved create_with_times(rand(1..9_999_999).to_s, completed_time: '2:15 pm', follow_up_time: '2:15 pm')
  end

  it 'saves date and time fields entered with the 24 hour time format preference' do
    @user.user_preference.update_columns(time_format: '24h:mm')
    expect_saved create_with_times(rand(1..9_999_999).to_s, completed_time: '14:15', follow_up_time: '14:15')
  end
end

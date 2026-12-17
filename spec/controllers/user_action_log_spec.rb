# frozen_string_literal: true

require 'rails_helper'

# Test user action logging from controller requests and preserve bigint tracker IDs.

RSpec.describe AddressesController, type: :controller do
  include AddressSupport

  def item
    @address
  end

  def object_class
    Address
  end

  def edit_form_prefix
    @edit_form_prefix = 'common_templates'
  end

  before_each_login_user

  it 'records an action for a controller' do
    setup_access :addresses
    setup_access :trackers

    create_items

    t0 = DateTime.now
    get :show, params: { id: @address.id, master_id: @master.id }

    res = Admin::UserActionLog.order(id: :desc).limit(1).first
    expect(res).to be_a Admin::UserActionLog
    expect(res.master_id).to eq @master.id
    expect(res.item_type).to eq 'addresses'
    expect(res.item_id).to eq @address.id
    expect(res.user_id).to eq @user.id
    expect(res.app_type_id).to eq @user.app_type_id
    expect(res.created_at).to be_between(t0, DateTime.now)
    expect(res.action).to eq 'show'
  end

  it 'persists tracker IDs larger than a 32-bit integer in item_id and index_action_ids' do
    tracker_id = 105_114_000_121
    index_tracker_ids = [tracker_id, 105_114_000_004]

    log = Admin::UserActionLog.create!(
      user_id: @user.id,
      app_type_id: @user.app_type_id,
      item_type: 'trackers',
      item_id: tracker_id,
      index_action_ids: index_tracker_ids
    )

    persisted_log = Admin::UserActionLog.find(log.id)
    expect(persisted_log.item_id).to eq(tracker_id)
    expect(persisted_log.index_action_ids).to eq(index_tracker_ids)
  end
end

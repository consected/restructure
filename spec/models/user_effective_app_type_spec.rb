# frozen_string_literal: true

# These model specs verify app type request context stays in memory across incidental
# user saves and that only the explicit persistence method updates users.app_type_id.
require 'rails_helper'

RSpec.describe User, type: :model do
  include ModelSupport

  before do
    @user, = create_user
    @stored_app_type_id = @user.app_type_id
    @other_app_type = create_app_type(name: "effective-app-#{SecureRandom.hex(4)}",
                                      label: 'Effective app type')
    enable_user_app_access(@other_app_type, @user)
  end

  it 'returns the effective app type through existing readers without persisting it on save' do
    @user.effective_app_type_id = @other_app_type.id

    expect(@user.app_type_id).to eq(@other_app_type.id)
    expect(@user.app_type).to eq(@other_app_type)

    @user.save!

    expect(User.find(@user.id).app_type_id).to eq(@stored_app_type_id)
  end

  it 'persists a selected app type only through persist_app_type!' do
    @user.persist_app_type!(@other_app_type.id)

    expect(@user.reload.app_type_id).to eq(@other_app_type.id)
  end

  it 'uses the effective slot for batch users without changing their saved app type' do
    allow(User).to receive(:batch_user).and_return(@user)

    expect(User.use_batch_user(@other_app_type)).to eq(@user)
    expect(@user.app_type_id).to eq(@other_app_type.id)
    expect(User.find(@user.id).app_type_id).to eq(@stored_app_type_id)
  end

  it 'does not clear an unavailable stored app type during an incidental save' do
    unavailable_app_type = create_app_type(name: "unavailable-app-#{SecureRandom.hex(4)}",
                                           label: 'Unavailable app type')
    # Seed a stale profile value that could exist before this request without running save callbacks.
    # rubocop:disable-next Rails/SkipsModelValidations
    User.where(id: @user.id).update_all(app_type_id: unavailable_app_type.id)

    user = User.find(@user.id)
    user.effective_app_type_id = @other_app_type.id
    user.first_name = 'Updated'
    user.save!

    expect(User.find(@user.id).app_type_id).to eq(unavailable_app_type.id)
  end
end

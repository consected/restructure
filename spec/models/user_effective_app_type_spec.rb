# frozen_string_literal: true

# These model specs verify temporary app type context updates role scopes and memoized role
# names without persisting user preferences, and that scoped switches restore after nesting
# or exceptions.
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
    expect(@user[:app_type_id]).to eq(@stored_app_type_id)
    expect(@user.will_save_change_to_app_type_id?).to be false

    @user.first_name = 'Updated'
    @user.save!

    expect(User.find(@user.id).app_type_id).to eq(@stored_app_type_id)
  end

  it 'refreshes a touched role association when the effective app type changes' do
    role_names = create_roles_for_two_app_types
    app_a = Admin::AppType.find(@stored_app_type_id)

    expect(@user.user_roles.active.to_sql).to match(/app_type_id.*= #{@stored_app_type_id}/)

    @user.effective_app_type_id = @other_app_type.id

    expect(@user.user_roles.active.to_sql).to match(/app_type_id.*= #{@other_app_type.id}/)
    expect(@user.user_roles.active.pluck(:role_name)).to include(role_names[:app_b])
    expect(@user.user_roles.active.pluck(:role_name)).not_to include(role_names[:app_a])

    @user.effective_app_type_id = app_a.id

    expect(@user.user_roles.active.to_sql).to match(/app_type_id.*= #{@stored_app_type_id}/)
    expect(@user.user_roles.active.pluck(:role_name)).to include(role_names[:app_a])
    expect(@user.user_roles.active.pluck(:role_name)).not_to include(role_names[:app_b])
  end

  it 'restores the persisted app type role scope when persist_app_type! clears the effective slot' do
    role_names = create_roles_for_two_app_types
    @user.user_roles.active.to_sql
    @user.effective_app_type_id = @other_app_type.id
    expect(@user.user_roles.active.pluck(:role_name)).to include(role_names[:app_b])

    @user.persist_app_type!(@stored_app_type_id)

    expect(@user.user_roles.active.to_sql).to match(/app_type_id.*= #{@stored_app_type_id}/)
    expect(@user.user_roles.active.pluck(:role_name)).to include(role_names[:app_a])
    expect(@user.user_roles.active.pluck(:role_name)).not_to include(role_names[:app_b])
  end

  it 'memoizes role names for the current effective app type' do
    role_names = create_roles_for_two_app_types
    expect(@user.app_type_role_names.map(&:last)).to include(role_names[:app_a])

    @user.effective_app_type_id = @other_app_type.id

    role_names_for_app_b = @user.app_type_role_names.map(&:last)
    expect(role_names_for_app_b).to include(role_names[:app_b])
    expect(role_names_for_app_b).not_to include(role_names[:app_a])
  end

  it 'keys role-name memo entries by app type before association caches are cleared' do
    role_names = create_roles_for_two_app_types
    expect(@user.app_type_role_names.map(&:last)).to include(role_names[:app_a])

    @user[:app_type_id] = @other_app_type.id
    role_names_for_app_b = @user.app_type_role_names.map(&:last)

    expect(role_names_for_app_b).to include(role_names[:app_b])
    expect(role_names_for_app_b).not_to include(role_names[:app_a])
  end

  it 'restores cached role names when a temporary app type scope ends' do
    role_names = create_roles_for_two_app_types
    expect(@user.role_names).to include(role_names[:app_a])

    @user.with_app_type(@other_app_type) do
      expect(@user.role_names).to include(role_names[:app_b])
      expect(@user.role_names).not_to include(role_names[:app_a])
    end

    expect(@user.role_names).to include(role_names[:app_a])
    expect(@user.role_names).not_to include(role_names[:app_b])
  end

  it 'restores cached role names when clearing an effective app type' do
    role_names = create_roles_for_two_app_types
    @user.effective_app_type_id = @other_app_type.id
    expect(@user.role_names).to include(role_names[:app_b])

    @user.send(:clear_effective_app_type)

    expect(@user.app_type_id).to eq(@stored_app_type_id)
    expect(@user.role_names).to include(role_names[:app_a])
    expect(@user.role_names).not_to include(role_names[:app_b])
  end

  it 'uses the configured app type in user_for_conf_snippet after the role association was touched' do
    role_names = create_roles_for_two_app_types
    @user.user_roles.active.to_sql
    allow(User).to receive(:find_active_by_email_or_id).with(@user.id).and_return(@user)

    resolved_user = DynamicModel.user_for_conf_snippet(user: @user.id, app_type: @other_app_type.id)

    expect(resolved_user).to equal(@user)
    expect(resolved_user.user_roles.active.pluck(:role_name)).to include(role_names[:app_b])
    expect(resolved_user.user_roles.active.pluck(:role_name)).not_to include(role_names[:app_a])
  end

  it 'uses the configured app type for a batch user after the role association was touched' do
    role_names = create_roles_for_two_app_types
    @user.user_roles.active.to_sql
    allow(User).to receive(:batch_user).and_return(@user)

    batch_user = User.use_batch_user(@other_app_type)

    expect(batch_user.user_roles.active.to_sql).to match(/app_type_id.*= #{@other_app_type.id}/)
    expect(batch_user.user_roles.active.pluck(:role_name)).to include(role_names[:app_b])
    expect(batch_user.user_roles.active.pluck(:role_name)).not_to include(role_names[:app_a])
    expect(User.find(@user.id).app_type_id).to eq(@stored_app_type_id)
  end

  it 'persists a selected app type only through persist_app_type!' do
    @user.persist_app_type!(@other_app_type.id)

    expect(@user.reload.app_type_id).to eq(@other_app_type.id)
  end

  it 'logs persisted app type changes when the diagnostic setting is enabled' do
    stub_const('Settings::LogUserAppTypeChanges', true)
    allow(Rails.logger).to receive(:info).and_call_original

    @user.persist_app_type!(@other_app_type.id)

    expect(Rails.logger).to have_received(:info).with(
      a_string_including("user_id=#{@user.id}", "old=#{@stored_app_type_id}", "new=#{@other_app_type.id}",
                         '/app/models/user.rb')
    )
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

  describe '#with_app_type' do
    it 'applies the app type for the block and restores an unset effective slot' do
      result = @user.with_app_type(@other_app_type) do
        expect(@user.app_type_id).to eq(@other_app_type.id)
        :block_result
      end

      expect(result).to eq(:block_result)
      expect(@user.app_type_id).to eq(@stored_app_type_id)
      expect(@user.instance_variable_get(:@effective_app_type_id_set)).to be_nil
    end

    it 'supports nested app type scopes and restores the previous effective type' do
      result = @user.with_app_type(@other_app_type) do
        nested_result = @user.with_app_type(@stored_app_type_id) do
          expect(@user.app_type_id).to eq(@stored_app_type_id)
          :nested_result
        end

        expect(nested_result).to eq(:nested_result)
        expect(@user.app_type_id).to eq(@other_app_type.id)
        :outer_result
      end

      expect(result).to eq(:outer_result)
      expect(@user.app_type_id).to eq(@stored_app_type_id)
      expect(@user.instance_variable_get(:@effective_app_type_id_set)).to be_nil
    end

    it 'restores the exact effective slot when the block raises' do
      @user.effective_app_type_id = @other_app_type.id

      expect do
        @user.with_app_type(@stored_app_type_id) do
          raise 'block failed'
        end
      end.to raise_error('block failed')

      expect(@user.app_type_id).to eq(@other_app_type.id)
      expect(@user.effective_app_type_id).to eq(@other_app_type.id)
      expect(@user.instance_variable_get(:@effective_app_type_id_set)).to be true
      expect(User.find(@user.id).app_type_id).to eq(@stored_app_type_id)
    end
  end

  it 'restores the template user app type after adding a role in another app' do
    template_user = User.template_user
    original_app_type_id = template_user.app_type_id
    allow(User).to receive(:template_user).and_return(template_user)

    create_user_role("template_restore_#{SecureRandom.hex(4)}", user: @user, app_type: @other_app_type)

    expect(template_user.app_type_id).to eq(original_app_type_id)
    expect(template_user.instance_variable_get(:@effective_app_type_id_set)).to be_nil
  end

  private

  def create_roles_for_two_app_types
    app_a = Admin::AppType.find(@stored_app_type_id)
    role_a = "effective_app_a_#{SecureRandom.hex(4)}"
    role_b = "effective_app_b_#{SecureRandom.hex(4)}"
    create_user_role(role_a, user: @user, app_type: app_a)
    create_user_role(role_b, user: @user, app_type: @other_app_type)

    { app_a: role_a, app_b: role_b }
  end
end

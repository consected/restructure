# frozen_string_literal: true

# These request specs force authorization caches to load from the stored app type
# before namespace resolution, then verify rendered roles and role-specific access.
require 'rails_helper'

RSpec.describe 'app type namespace role cache', type: :request do
  include ModelSupport

  around do |example|
    previous_setting = Settings::TwoFactorAuthDisabledForUser
    change_setting('TwoFactorAuthDisabledForUser', true)
    example.run
  ensure
    change_setting('TwoFactorAuthDisabledForUser', previous_setting)
  end

  before do
    @user, = create_user
    @app_a = @user.app_type
    @stored_app_type_id = @app_a.id
    @app_b = create_app_type(name: "role-cache-app-#{SecureRandom.hex(4)}",
                             label: 'Role cache app')
    enable_user_app_access(@app_b, @user)

    @role_a = "namespace_role_a_#{SecureRandom.hex(4)}"
    @role_b = "namespace_role_b_#{SecureRandom.hex(4)}"
    create_user_role(@role_a, user: @user, app_type: @app_a)
    create_user_role(@role_b, user: @user, app_type: @app_b)
    create_role_access(@app_a, @role_a, :create_master)
    create_role_access(@app_b, @role_b, :view_reports)
    @pre_resolver_snapshots = []
  end

  def create_role_access(app_type, role_name, resource_name)
    Admin::UserAccessControl.create!(
      app_type:,
      role_name:,
      resource_type: :general,
      resource_name:,
      access: :read,
      current_admin: @admin
    )
  end

  def prime_role_caches_before_namespace_resolution
    user_id = @user.id
    snapshots = @pre_resolver_snapshots
    role_a = @role_a
    role_b = @role_b

    allow_any_instance_of(ApplicationController)
      .to receive(:log_access_for_current_user).and_wrap_original do |original|
        controller = original.receiver
        user = controller.current_user
        if user&.id == user_id
          snapshot = {
            app_type_id: user.app_type_id,
            association_roles: user.user_roles.active.to_a.map(&:role_name).sort,
            role_names: user.role_names.sort,
            can_create_master: !!user.has_access_to?(:access, :general, :create_master),
            can_view_reports: !!user.has_access_to?(:access, :general, :view_reports)
          }
          snapshots << snapshot
          expected_role = snapshot[:app_type_id] == @app_a.id ? role_a : role_b
          expect(snapshot[:role_names]).to eq([expected_role])
        end
        original.call
      end
  end

  def expect_namespaced_roles(app_type, role_name, stored_app_type_id)
    match = response.body.match(/_fpa\.state\.current_user_roles\s*=\s*(\[[^\]]*\])/m)
    expect(match).to be_present, 'response did not render _fpa.state.current_user_roles'

    actual_roles = JSON.parse(match[1])
    expect(actual_roles).to eq([role_name]),
                            "expected namespace #{app_type.name} roles [#{role_name.inspect}], " \
                            "got #{actual_roles.inspect}"
    expect(controller.current_user.app_type_id).to eq(app_type.id)
    expect(User.find(@user.id).read_attribute(:app_type_id)).to eq(stored_app_type_id)

    snapshot = @pre_resolver_snapshots.last
    expect(snapshot[:app_type_id]).to eq(stored_app_type_id)
    expected_stored_role = stored_app_type_id == @app_a.id ? @role_a : @role_b
    expect(snapshot[:association_roles]).to eq([expected_stored_role])
    expect(snapshot[:role_names]).to eq([expected_stored_role])
    expect(snapshot[:can_create_master]).to eq(stored_app_type_id == @app_a.id)
    expect(snapshot[:can_view_reports]).to eq(stored_app_type_id == @app_b.id)
  end

  it 'uses namespace roles after role and access caches were read for the stored app type' do
    sign_in @user
    prime_role_caches_before_namespace_resolution

    get namespaced_path(@app_b, '/masters/search')

    expect(response).to have_http_status(:ok)
    expect_namespaced_roles(@app_b, @role_b, @stored_app_type_id)
    nav_labels = controller.instance_variable_get(:@primary_navs).pluck(:label)
    expect(nav_labels).to include('Reports')
    expect(nav_labels).not_to include('Create Master')

    get namespaced_path(@app_b, '/reports')

    expect(response).to have_http_status(:ok)
    expect(User.find(@user.id).read_attribute(:app_type_id)).to eq(@stored_app_type_id)

    get namespaced_path(@app_b, '/masters/new')

    expect(response).to have_http_status(:unauthorized)
    expect(User.find(@user.id).read_attribute(:app_type_id)).to eq(@stored_app_type_id)

    # A second request uses app A while the profile column points to app B.
    User.where(id: @user.id).update_all(app_type_id: @app_b.id) # rubocop:disable Rails/SkipsModelValidations

    get namespaced_path(@app_a, '/masters/search')

    expect(response).to have_http_status(:ok)
    expect_namespaced_roles(@app_a, @role_a, @app_b.id)
    nav_labels = controller.instance_variable_get(:@primary_navs).pluck(:label)
    expect(nav_labels).to include('Create Master')
    expect(nav_labels).not_to include('Reports')

    get namespaced_path(@app_a, '/masters/new')

    expect(response).to have_http_status(:ok)
    expect(User.find(@user.id).read_attribute(:app_type_id)).to eq(@app_b.id)

    get namespaced_path(@app_a, '/reports')

    expect(response).to have_http_status(:unauthorized)
    expect(User.find(@user.id).read_attribute(:app_type_id)).to eq(@app_b.id)
  end
end

# frozen_string_literal: true

class Admin < ActiveRecord::Base
  @admin_optional = true

  include AdminHandler
  include RegistrationHandler
  include StandardAuthentication

  # A configuration allows two factor authentication to be disabled for the app server
  if two_factor_auth_disabled
    devise :database_authenticatable, :trackable, :timeoutable, :lockable, :validatable
  else
    devise :trackable, :timeoutable, :lockable, :validatable, :two_factor_authenticatable
  end

  include StandardAuthenticationSafeOtp

  before_validation :prevent_email_change, on: :update
  before_validation :prevent_re_enabling_admin, on: :update
  before_validation :prevent_creating_admin, on: :create
  before_save :restrict_capabilities

  validate :only_allow_disable
  after_update :unlock_account

  def enabled?
    !disabled
  end

  def timeout_in
    Settings::AdminTimeout
  end

  # Devise trackable/lockable saves the admin record on every sign-in and failed
  # login attempt. Only clear the whole Rails cache when the disabled flag
  # actually changes, to avoid destroying the shared template/fragment cache
  # (and server_cache_version) on routine sign-ins.
  def clear_rails_cache_on_save?
    saved_change_to_disabled?
  end

  # Standard Devise callback to allow accounts to be disabled or expired
  def active_for_authentication?
    otp_secret # prime the corruption flag so the check is self-contained
    super && !disabled && !account_expired? && !otp_secret_decryption_failed?
  end

  # Standard Devise callback to tell user that an account has been disabled or expired
  def inactive_message
    if disabled
      :account_has_been_disabled
    elsif account_expired?
      :account_expired
    elsif otp_secret_decryption_failed?
      :otp_secret_invalid
    else
      super
    end
  end

  # Get the user that corresponds to this admin
  # @return [User | nil]
  def matching_user
    @matching_user ||= User.active.find_by(email:)
  end

  # Bind the signed-in user to this admin for the current request, so matching_user is the same instance.
  # The user is checked in memory, since it was loaded from the database for this request.
  # @param [User] user the signed-in user
  # @return [User | nil] the bound user, or nil if the user is not an active user with this admin's email
  def bind_matching_user(user)
    return unless user && user.email == email && !user.try(:disabled)

    @matching_user = user
  end

  # Get the current app type for the user that corresponds to this admin
  # @return [Admin::AppType | nil]
  def matching_user_app_type
    matching_user&.app_type
  end

  def matching_user_app_type=(app_type)
    return unless matching_user

    matching_user.effective_app_type_id = app_type&.id
  end

  #
  # Get an admin that matches the current user's email, if one exists
  # @param [User] user
  # @return [Admin]
  def self.for_user(user)
    @for_user ||= active.find_by(email: user.email)
  end

  # Set the matching user's app type forcefully, to override the current value
  # This facilitates app type importing and automatic migrations
  # attr_writer :matching_user_app_type

  # Simple way to ensure that the current admin is allowed to create, re-enable, and update another admin.
  def can_manage_admins?
    (ENV['FPHS_ADMIN_SETUP'] == 'yes' && !current_admin) || (Settings::AllowAdminsToManageAdmins && !!current_admin)
  end

  def to_s
    email
  end

  def authentication_token=(_); end

  def authentication_token; end

  # method provided by devise database_authenticable module.
  def send_password_change_notification
    # do not notify the admins for now
  end

  #
  # Can an admin administer this "capability"
  # Typically the capability_name is an admin controller name, but
  # this is sometimes overridden to group controllers into specific capabilities.
  # such as 'redcap'
  # @param [String] capability_name
  # @return [true | false]
  def can_admin?(capability_name)
    cap = capabilities&.reject(&:blank?)
    cap.nil? || cap.empty? || capability_name.to_s.in?(cap)
  end

  protected

  def unlock_account
    return unless access_locked? && saved_change_to_encrypted_password?

    self.locked_at = nil
    self.failed_attempts = nil
  end

  def prevent_email_change
    errors.add(:email, 'change not allowed!') if id == current_admin&.id && email_changed? && persisted?
  end

  def prevent_re_enabling_admin
    return unless disabled_changed? && persisted? && disabled != true && disabled_was == true && !can_manage_admins?

    errors.add(:disabled, 'change not allowed!')
  end

  def prevent_creating_admin
    errors.add(:admin, 'can only create admins in console') unless can_manage_admins?
  end

  def only_allow_disable
    return if can_manage_admins?
    return unless !disabled && disabled_changed? && !disabled_was != true # TODO: simplify

    errors.add(:admin, 'can not re-enable administrators')
  end

  #
  # Restrict the capabilities of a new admin to match the set of capabilities the current admin has
  # If the current admin is unrestricted, just return without making any changes.
  # This has the positive side-effect that the current admin can not add capabilities to themselves.
  def restrict_capabilities
    return unless current_admin&.capabilities&.reject(&:blank?)&.present?

    if capabilities&.reject(&:blank?)&.present?
      self.capabilities &= current_admin.capabilities
    else
      self.capabilities = current_admin.capabilities
    end
  end
end

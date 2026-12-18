# frozen_string_literal: true

# A Devise user (there are scopes for user and admin in Devise).
# The core functionality for authentication (password, MFA and token), and associations
# with authorization models are handled through this model.
class User < ActiveRecord::Base
  include AdminHandler
  include RegistrationHandler
  include StandardAuthentication
  include UserAccessHandler
  include UserRoleHandler

  acts_as_token_authenticatable

  supported_modules = %i[trackable timeoutable lockable validatable]
  supported_modules += %i[registerable confirmable recoverable] if Settings::AllowUsersToRegister
  if two_factor_auth_disabled
    supported_modules << :database_authenticatable
  else
    supported_modules += [:two_factor_authenticatable]
  end

  devise(*supported_modules)

  include StandardAuthenticationSafeOtp

  belongs_to :admin
  has_one :contact_info, class_name: 'Users::ContactInfo', foreign_key: :user_id
  has_one :user_preference, autosave: true, inverse_of: :user, validate: false

  belongs_to :app_type, class_name: 'Admin::AppType', optional: true

  attr_accessor :terms_of_use, :client_localized
  attr_reader :effective_app_type_id

  default_scope -> { order email: :asc }
  scope :not_template, -> { where('email NOT LIKE ?', Settings::TemplateUserEmailPatternForSQL) }

  before_validation :set_current_user_on_user_preferences
  before_create :build_user_preference_on_create
  before_save :set_app_type
  before_save :log_app_type_change

  # App type used by the current request or a temporary in-process operation. It is
  # deliberately separate from the persisted users.app_type_id column.
  def effective_app_type_id=(id)
    id = id.id if id.is_a?(Admin::AppType)
    previous_app_type_id = app_type_id
    @effective_app_type_id_set = true
    @effective_app_type_id = id
    @effective_app_type = nil
    clear_assoc_cache if previous_app_type_id != id
  end

  # Temporarily use an app type without changing the user's persisted preference.
  # @param app_type_or_id [Admin::AppType, Integer] app type to use in the block
  # @yield block executed with the temporary app type context
  # @return [Object] the value returned by the block
  def with_app_type(app_type_or_id)
    previous_effective_app_type_set = @effective_app_type_id_set
    previous_effective_app_type_id = @effective_app_type_id
    previous_effective_app_type = @effective_app_type

    self.effective_app_type_id = app_type_or_id
    yield
  ensure
    current_app_type_id = app_type_id
    @effective_app_type_id_set = previous_effective_app_type_set
    @effective_app_type_id = previous_effective_app_type_id
    @effective_app_type = previous_effective_app_type
    clear_assoc_cache if current_app_type_id != app_type_id
  end

  def app_type_id
    return effective_app_type_id if @effective_app_type_id_set

    super
  end

  def app_type
    return super unless @effective_app_type_id_set
    return if effective_app_type_id.nil?
    return @effective_app_type if @effective_app_type&.id == effective_app_type_id

    @effective_app_type = Admin::AppType.find_by(id: effective_app_type_id)
  end

  # Explicitly persist a user-selected app type. Request and background-job context
  # must use #effective_app_type_id= instead, so ordinary Devise and tracking saves
  # cannot change the profile's default application.
  def persist_app_type!(id)
    clear_effective_app_type
    self.app_type_id = id.is_a?(Admin::AppType) ? id.id : id
    association(:app_type).reset
    save!
  end

  validates :first_name,
            presence: {
              if: -> { required_for_self_registration? }
            },
            length: {
              maximum: 50,
              allow_nil: true
            }

  validates :last_name,
            presence: {
              if: -> { required_for_self_registration? }
            },
            length: {
              maximum: 50,
              allow_nil: true
            }

  # country_code and terms_of_use are enforced if user self registration is enabled
  validates :country_code,
            presence: {
              if: -> { required_for_self_registration? && !disabled && not_self_registration? },
              message: 'must be selected'
            },
            length: {
              is: 2,
              allow_blank: true,
              message: ApplicationHelper::DoNotDisplayErrorMessage
            }

  validates :terms_of_use,
            acceptance: {
              if: -> { required_for_self_registration? && !disabled && not_self_registration? }
            }

  # The validations error is not shown to the user since the terms_of_use acceptance error is sufficient.
  # See notes app/views/devise/shared/_error_messages.html.erb
  validates :terms_of_use_accepted,
            presence: {
              if: -> { required_for_self_registration? && !disabled && not_self_registration? },
              message: ApplicationHelper::DoNotDisplayErrorMessage
            }

  validate :prevent_disable_template_user

  #
  # The template user is assigned to newly created roles to ensure they are exported
  # in an app type export, even if there are no other matching users on the target server
  def self.template_user
    tue = Settings::TemplateUserEmail.downcase
    res = find_by(email: tue)

    Rails.logger.error "template_user #{tue} does not exist" unless res
    res
  end

  # Get the admin that corresponds to this user
  # @return [Admin | nil]
  def matching_admin
    Admin.active.where(email: email.downcase).first
  end

  #
  # The batch_user is the User instance for the user specified in Settings::BatchUserEmail
  def self.batch_user
    e = Settings::BatchUserEmail
    # Use the admin email as the user - this assumes that the equivalent user has been set up for automated use
    find_by(email: e.downcase)
  end

  #
  # Make the batch user usable by ensuring it has the desired app type set as the current app
  # @param [Admin::AppType | Integer] with_app - the app type (or id) to use the batch user with
  # @return [User] - the batch user instance
  def self.use_batch_user(with_app)
    bu = batch_user
    return unless bu

    raise FphsException, 'use_batch_user must specify an app' unless with_app

    with_app = with_app.id if with_app.is_a? Admin::AppType
    bu.effective_app_type_id = with_app
    bu
  end

  #
  # Return a list of Hash results for active users
  # each record being {id: id, value: id, name: email}
  # Used by the DefinitionsController
  def self.active_id_name_list(_filter = nil)
    active.map { |u| { id: u.id, value: u.id, name: u.email } }
  end

  #
  # Return a list of array [user email, id] pairs
  # where the user email has the string "[disabled]" appended
  # if the user record is disabled
  # Used by editable reports
  def self.all_name_value_enable_flagged(type_filter = nil)
    if type_filter && type_filter[:disabled] == false
      res = active
      type_filter.delete :disabled
    else
      res = all
    end

    res.map { |u| ["#{u.email} #{'[disabled]' if u.disabled}", u.id] }
  end

  #
  # The remaining timeout time for a user session, based on the
  # app configuration, or the default for the server
  # @return [Integer] number of minutes remaining
  def timeout_in
    return @timeout_in if @timeout_in

    ust = Admin::AppConfiguration.value_for(:user_session_timeout)
    @timeout_in = if ust.blank?
                    Settings::UserTimeout
                  else
                    ust.to_i.minutes
                  end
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

  # By default, the user is redirected to the login page after registration.
  # Uncomment if the path needs to change.
  # def after_sign_up_path_for(resource)
  #   super
  # end
  #
  # Simply return the email for the user if a string is requested
  # @return [String]
  def to_s
    email
  end

  #
  # Validate the user's current app type, ensuring that access controls grant access to it
  # @return [Boolean]
  def app_type_valid?
    app_type_id.in? accessible_app_type_ids
  end

  # App Types (ids) this user can access.
  # This is *cached*, so is preferable to use in most cases
  # @return [Array{Integer}]
  def accessible_app_type_ids
    Admin::AppType.all_ids_available_to(self)
  end

  #
  # App Types this user can access
  # @return [Array{Admin::AppType}]
  def accessible_app_types
    Admin::AppType.all_available_to(self)
  end

  #
  # Get the role names for the user in the current app type, or if
  # conditions specifies :app_type_id, use that instead
  # @param [<Type>] conditions <description>
  # @option conditions [<Type>] :<key> <description>
  # @option conditions [<Type>] :<key> <description>
  # @option conditions [<Type>] :<key> <description>
  # @return [<Type>] <description>
  def app_type_role_names(conditions = {})
    @app_type_role_names = {} if user_roles_updated? || user_access_controls_updated?
    @app_type_role_names ||= {}

    alt_app_type_id = conditions[:app_type_id] || app_type_id
    cache_key = [conditions, alt_app_type_id]

    got = @app_type_role_names[cache_key]
    return got if got

    role_query = Admin::UserRole.active_app_roles(self, app_type: [alt_app_type_id, nil])
    role_query = role_query.select('app_type_id, role_name').distinct.order(app_type_id: :asc)
    @app_type_role_names[cache_key] = role_query.pluck(:app_type_id, :role_name)
  end

  # Send user confirmation email if self registering
  # method provided by devise confirmable module; Override so job notifications can be executed
  def send_on_create_confirmation_instructions
    return unless required_for_self_registration?

    generate_confirmation_token! unless @raw_confirmation_token
    Users::Confirmations.notify self
  end

  # method provided by devise recoverable module; Override so job notifications can be executed
  def send_reset_password_instructions
    return if a_template_or_batch_user? || !allow_users_to_register?

    if disabled
      raise FphsGeneralError,
            'User profile does not exist or was disabled - contact an administrator to reset the password'
    end

    if do_not_email
      raise FphsGeneralError,
            "User profile set to 'no email' - contact an administrator to reset the password"
    end

    token = set_reset_password_token
    options = { reset_password_hash: token }
    Users::PasswordRecovery.notify self, options
    token
  end

  def resend_confirmation_instructions
    return if a_template_or_batch_user? || !allow_users_to_register?

    generate_confirmation_token! unless @raw_confirmation_token
    Users::Confirmations.notify self
  end

  # method provided by devise database_authenticable module; Override so job notifications can be executed
  def send_password_change_notification
    return if a_template_or_batch_user? || !allow_users_to_register? || do_not_email

    Users::PasswordChanged.notify self
  end

  protected

  # Override included functionality that ensures an administrator has been set
  # Limit it to check for an administrator when email or disabled flag change
  # This is required since user tracking and password updates are allowed in
  # standard operation, but the user can not reset a disabled flag or their email address
  def ensure_admin_set
    if !admin_set? && !persisted?
      errors.add(:admin, 'account must be used to create user')
      return false
    end

    if email_changed? && persisted? && !admin_set?
      errors.add(:email, 'change not allowed!')
      return false
    end

    if disabled_changed? && persisted? && !admin_set?
      errors.add(:disabled, 'change not allowed! (no admin set?)')
      return false
    end

    true
  end

  # Ensure that the app type being set for the user is valid and accessible to him
  def set_app_type
    # Only validate an actual persisted-column change. Devise and other incidental saves
    # must not rewrite this profile hint based on a request's effective app type.
    return unless will_save_change_to_app_type_id?

    stored_app_type_id = self[:app_type_id]
    self[:app_type_id] = nil if stored_app_type_id &&
                                !stored_app_type_id.in?(Admin::AppType.all_ids_available_to(self))
  end

  def log_app_type_change
    return unless Settings::LogUserAppTypeChanges && persisted? && will_save_change_to_app_type_id?

    caller_frames = caller_locations.filter_map do |location|
      next unless location.path.include?('/app/')

      "#{location.path}:#{location.lineno}"
    end.first(5)
    Rails.logger.info(
      "Persisted app_type_id change user_id=#{id} old=#{attribute_in_database('app_type_id')} " \
      "new=#{self[:app_type_id]} caller=#{caller_frames.join(' | ')}"
    )
  end

  # Devise trackable/lockable saves the user record on every sign-in and failed
  # login attempt. Only clear the whole Rails cache when the disabled flag
  # actually changes, to avoid destroying the shared template/fragment cache
  # (and server_cache_version) on routine sign-ins.
  def clear_rails_cache_on_save?
    saved_change_to_disabled?
  end

  def password_required?
    return false if a_template_or_batch_user?

    super
  end

  private

  def clear_effective_app_type
    return unless @effective_app_type_id_set

    previous_app_type_id = @effective_app_type_id
    @effective_app_type_id_set = false
    @effective_app_type_id = nil
    @effective_app_type = nil
    clear_assoc_cache if previous_app_type_id != self[:app_type_id]
  end

  def set_current_user_on_user_preferences
    user_preference&.current_user = self
  end

  def build_user_preference_on_create
    build_user_preference({ current_user: self }) unless a_template_or_batch_user?
  end

  def prevent_disable_template_user
    return unless email == Settings::TemplateUserEmail && disabled && disabled_changed?

    raise FphsException, "Do not attempt to disable the template user: #{email}"
  end
end

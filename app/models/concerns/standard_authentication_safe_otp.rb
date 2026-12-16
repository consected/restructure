# frozen_string_literal: true

module StandardAuthenticationSafeOtp
  extend ActiveSupport::Concern

  # Single safe rescue point for otp_secret reads via the generated attribute method,
  # direct hash access (obj[:otp_secret]), dirty tracking, and similar paths that
  # go through AR's _read_attribute.
  # Disabled accounts return nil without decrypting, so no warning is logged for them.
  def _read_attribute(attr_name, &)
    return nil if attr_name.to_s == 'otp_secret' && disabled_account?

    super
  rescue ActiveRecord::Encryption::Errors::Decryption => e
    raise unless attr_name.to_s == 'otp_secret'

    handle_otp_secret_decryption_failure(e)
    nil
  end

  # Active Record's read_attribute (used by user[:otp_secret]) bypasses _read_attribute,
  # so route the otp_secret column through the same disabled-account guard and rescue.
  # The canonical string name is always passed, because symbol lookups do not match the attribute hash.
  def read_attribute(attr_name, &)
    return _read_attribute('otp_secret', &) if attr_name.to_s == 'otp_secret'

    super
  end

  # Excludes otp_secret before ActiveModel reads the attributes, so it is never decrypted
  # for serialization (for example the admin JSON index). Devise's force_except only adds
  # to :except, so this exclusion still applies when it is set.
  def serializable_hash(options = nil)
    options = options.try(:dup) || {}
    options[:except] = Array(options[:except]) + ['otp_secret']
    super(options)
  end

  # Override the devise-two-factor otp_secret reader to use the safe low-level
  # reader, skipping the legacy attr_encrypted fallback path which is not used
  # in this Rails 7 application.
  def otp_secret
    _read_attribute('otp_secret')
  end

  # Decrypting read for the few callers that must have the secret even when the account
  # is disabled (the SHA256 re-encryption migration and the devise_two_factor rake task).
  # Ordinary reads should use otp_secret, which returns nil for disabled accounts.
  def otp_secret_for_authentication
    @attributes.fetch_value('otp_secret')
  rescue ActiveRecord::Encryption::Errors::Decryption => e
    handle_otp_secret_decryption_failure(e)
    nil
  end

  # Bulk attributes without otp_secret, so the secret is never decrypted here.
  # Other encrypted attributes still raise if corrupt.
  def attributes
    attribute_names.index_with do |name|
      name == 'otp_secret' ? nil : _read_attribute(name)
    end
  end

  # Override the writer so that setting a new otp_secret after corruption
  # first nullifies the raw DB value, preventing AR dirty-tracking from
  # re-reading the undecryptable ciphertext during save.
  # Proactively reads the current value so the decryption failure flag is set
  # even when the reader hasn't been called yet (e.g. admin reset flow).
  # Uses the explicit read so this also works for disabled accounts, whose reader returns nil.
  def otp_secret=(value)
    otp_secret_for_authentication # ensure @otp_secret_decryption_failed is populated if corrupt
    if @otp_secret_decryption_failed
      # Write nil directly to the DB. Intentionally un-audited: this clears a
      # corrupt ciphertext so the subsequent encrypted write (via super) succeeds.
      self.class.where(id: id).update_all(otp_secret: nil) if persisted?
      # Reset the in-memory AR attribute to nil without a full reload, so that
      # other unsaved attribute changes on this record are preserved.
      @attributes.write_from_database('otp_secret', nil) if @attributes.key?('otp_secret')
      @otp_secret_decryption_failed = false
    end
    super
  end

  def otp_secret_decryption_failed?
    @otp_secret_decryption_failed == true
  end

  # Active Record's dup reads every attribute (via ActiveModel::Dirty#init_attributes),
  # which would decrypt otp_secret and raise if it is corrupt. Give the copy a safe value instead.
  def initialize_dup(other)
    source = other.instance_variable_get(:@attributes)
    if source.key?('otp_secret')
      attrs = source.except('otp_secret')
      attrs['otp_secret'] = copy_otp_secret_attribute(other, source['otp_secret'])
      @attributes = ActiveModel::AttributeSet.new(attrs)
    end
    @otp_secret_decryption_failed = false
    super
  end

  # Whether the loaded record is a disabled account. Partial selects that omit `disabled`
  # cannot tell, so they fall back to the normal read instead of raising MissingAttributeError.
  def disabled_account?
    has_attribute?('disabled') && disabled
  end

  # Whether a secret is stored, for the admin lists. Disabled accounts report false, matching
  # their reader. For enabled accounts the raw column is checked so no decryption is attempted.
  def otp_secret_set?
    return false if disabled_account?

    read_attribute_before_type_cast('otp_secret').present?
  end

  # Whether an enabled account has a stored secret that cannot be decrypted. Used only by the
  # admin lists: it does not log or set the failure flag, so it can run for every row.
  # Disabled accounts and accounts with no stored secret are never reported as corrupt.
  def otp_secret_corrupt?
    return false unless otp_secret_set?

    @attributes.fetch_value('otp_secret')
    false
  rescue ActiveRecord::Encryption::Errors::Decryption
    true
  end

  # Login and 2FA code checks need the secret even for disabled accounts, so the explicit
  # read is used here. Devise then rejects disabled accounts in active_for_authentication?,
  # which keeps the "account disabled" message and failed-attempt handling unchanged.
  def validate_and_consume_otp!(code, options = {})
    super(code, { otp_secret: otp_secret_for_authentication }.merge(options))
  end

  private

  # Copies the otp_secret attribute for dup without decrypting it where possible.
  # Disabled accounts and unreadable values give a nil copy; readable values keep the ciphertext.
  def copy_otp_secret_attribute(other, secret)
    return secret.with_value_from_database(nil) if other.disabled_account?
    # Unsaved values assigned in memory are already plaintext, so they can be copied directly.
    return secret if secret.came_from_user?

    secret.value # raises if the stored ciphertext cannot be decrypted
    secret.with_value_from_database(secret.value_before_type_cast)
  rescue ActiveRecord::Encryption::Errors::Decryption
    secret.with_value_from_database(nil)
  end

  # Marks the secret as failed. Logs a warning once per record, with a cleaned backtrace,
  # but only for enabled accounts.
  def handle_otp_secret_decryption_failure(error)
    already_failed = @otp_secret_decryption_failed
    @otp_secret_decryption_failed = true
    return if already_failed || disabled_account?

    backtrace = Rails.backtrace_cleaner.clean(error.backtrace).first(8)
    Rails.logger.warn do
      "otp_secret decryption failed for #{self.class.name} id=#{id}: #{error.message}\n#{backtrace.join("\n")}"
    end
  end
end

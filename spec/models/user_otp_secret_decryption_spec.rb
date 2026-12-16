# frozen_string_literal: true

# Purpose: Verify that a User with a corrupted (undecryptable) otp_secret column
# does not raise ActiveRecord::Encryption::Errors::Decryption. Instead, the
# SafeOtp concern should:
#   - return nil from otp_secret
#   - flag otp_secret_decryption_failed? as true
#   - block login via active_for_authentication? returning false
#   - report :otp_secret_invalid as the inactive_message
#   - allow admin recovery via reset_two_factor_auth
#   - avoid decrypting disabled users' secrets during routine reads, serialization and duplication
#
# Related issue: consected/restructure#1226

require 'rails_helper'

RSpec.describe User, 'OTP secret decryption handling' do
  include UserSupport

  before :each do
    create_admin
    @user, = create_user
  end

  describe 'when otp_secret is corrupted' do
    before :each do
      # Bypass ActiveRecord encryption to write raw garbage to the column
      User.connection.execute("UPDATE users SET otp_secret = 'not-a-valid-cipher' WHERE id = #{@user.id}")
      @user.reload
    end

    it 'returns nil from otp_secret without raising' do
      expect(@user.otp_secret).to be_nil
    end

    it 'reports otp_secret_decryption_failed? as true' do
      @user.otp_secret # trigger the read
      expect(@user.otp_secret_decryption_failed?).to be true
    end

    it 'blocks authentication without a prior explicit otp_secret read' do
      # active_for_authentication? must prime the flag itself (no manual otp_secret call here)
      expect(@user.active_for_authentication?).to be false
    end

    it 'returns false from active_for_authentication?' do
      @user.otp_secret # trigger the read
      expect(@user.active_for_authentication?).to be false
    end

    it 'returns :otp_secret_invalid from inactive_message' do
      @user.otp_secret # trigger the read
      expect(@user.inactive_message).to eq(:otp_secret_invalid)
    end
  end

  describe 'when an enabled user has a corrupted otp_secret' do
    before :each do
      User.connection.execute("UPDATE users SET otp_secret = 'not-a-valid-cipher' WHERE id = #{@user.id}")
      @user.reload
    end

    it 'reports the stored secret as corrupt for the admin list, without logging or setting the flag' do
      allow(Rails.logger).to receive(:warn)

      expect(@user.otp_secret_corrupt?).to be true
      expect(@user.otp_secret_decryption_failed?).to be false
      expect(Rails.logger).not_to have_received(:warn)
    end

    it 'warns once with a backtrace and can be duplicated without raising' do
      warnings = []
      allow(Rails.logger).to receive(:warn) { |&block| warnings << block.call }

      expect(@user.otp_secret).to be_nil
      expect(@user.otp_secret).to be_nil
      expect { @user.dup }.not_to raise_error

      expect(warnings.size).to eq(1)
      expect(warnings.first).to include('Decryption', 'standard_authentication_safe_otp.rb')
    end
  end

  describe 'when a disabled user has a corrupted otp_secret' do
    before :each do
      @user.update!(disabled: true, current_admin: @admin)
      User.connection.execute("UPDATE users SET otp_secret = 'not-a-valid-cipher' WHERE id = #{@user.id}")
      @user.reload
    end

    it 'does not report a corrupt secret for a disabled user' do
      expect(@user.otp_secret_corrupt?).to be false
    end

    it 'reads, serializes, inspects, duplicates and authenticates without decrypting or warning' do
      allow(Rails.logger).to receive(:warn)

      expect(@user.otp_secret).to be_nil
      expect(@user.attributes['otp_secret']).to be_nil
      expect(@user[:otp_secret]).to be_nil
      expect(@user.read_attribute(:otp_secret)).to be_nil
      expect { @user.as_json }.not_to raise_error
      expect { @user.inspect }.not_to raise_error
      expect { @user.dup }.not_to raise_error
      expect(@user.active_for_authentication?).to be false
      expect(@user.inactive_message).to eq(:account_has_been_disabled)
      expect(@user.otp_secret_set?).to be false

      expect(@user.otp_secret_decryption_failed?).to be false
      expect(Rails.logger).not_to have_received(:warn)
    end

    it 'can have 2FA reset while still disabled' do
      allow(User).to receive(:two_factor_auth_disabled).and_return(false)

      @user.current_admin = @admin
      @user.reset_two_factor_auth
      @user.save!
      @user.reload

      expect(@user.disabled).to be true
      expect(@user.otp_secret_for_authentication).to be_present
      expect(@user.otp_secret_decryption_failed?).to be false
    end

    it 'can be re-enabled and have 2FA reset in one save' do
      allow(User).to receive(:two_factor_auth_disabled).and_return(false)

      @user.disabled = false
      @user.current_admin = @admin
      @user.reset_two_factor_auth
      @user.save!
      @user.reload

      expect(@user.disabled).to be false
      expect(@user.otp_secret).to be_present
      expect(@user.otp_secret_decryption_failed?).to be false
    end
  end

  describe 'disabled user with a valid otp_secret' do
    before :each do
      @user.current_admin = @admin
      @user.otp_secret = User.generate_otp_secret
      @user.save!
      @user.disable!
    end

    it 'still validates a correct one-time code so the account disabled message applies' do
      code = ROTP::TOTP.new(@user.otp_secret_for_authentication).now

      expect(@user.validate_and_consume_otp!(code)).to be_truthy
      expect(@user.inactive_message).to eq(:account_has_been_disabled)
    end
  end

  describe 'partial selects that omit the disabled and otp_secret columns' do
    it 'can still read attributes and duplicate the record' do
      partial = User.select(:id, :email).find(@user.id)

      expect { partial.attributes }.not_to raise_error
      expect { partial.dup }.not_to raise_error
    end
  end

  describe 'serializing a user with a valid otp_secret' do
    before :each do
      @user.current_admin = @admin
      @user.otp_secret = User.generate_otp_secret
      @user.save!
      @user.reload
    end

    it 'never includes the secret in as_json, even with force_except' do
      expect(@user.as_json).not_to have_key('otp_secret')
      expect(@user.serializable_hash(force_except: [])).not_to have_key('otp_secret')
    end

    it 'still reports the secret as set for an enabled user' do
      expect(@user.otp_secret_set?).to be true
    end

    it 'reports the secret as not set for a disabled user, even when one is stored' do
      @user.disable!

      expect(@user.otp_secret_set?).to be false
    end

    it 'does not call the otp_secret reader while serializing' do
      expect(@user).not_to receive(:otp_secret)

      @user.as_json
    end

    it 'reads the secret for an enabled user under symbol and string keys' do
      expect(@user[:otp_secret]).to eq(@user.otp_secret_for_authentication)
      expect(@user['otp_secret']).to eq(@user.otp_secret_for_authentication)
    end
  end

  describe 'duplicating a user with a valid otp_secret' do
    it 'keeps the stored secret on the copy' do
      @user.current_admin = @admin
      @user.otp_secret = User.generate_otp_secret
      @user.save!
      @user.reload

      expect(@user.dup.otp_secret).to eq(@user.otp_secret)
    end
  end

  describe 'non-otp_secret attribute decryption errors are not swallowed' do
    before :each do
      User.connection.execute("UPDATE users SET otp_secret = 'not-a-valid-cipher' WHERE id = #{@user.id}")
      @user.reload
    end

    it 'raises decryption errors for non-otp_secret attributes via attributes' do
      # Simulate a Decryption failure on a non-otp attribute at the _read_attribute level;
      # the attributes override must re-raise it (not silence it like it does for otp_secret).
      original_read = @user.method(:_read_attribute)
      allow(@user).to receive(:_read_attribute) do |attr_name, &block|
        raise ActiveRecord::Encryption::Errors::Decryption if attr_name.to_s == 'email'

        original_read.call(attr_name, &block)
      end
      expect { @user.attributes }.to raise_error(ActiveRecord::Encryption::Errors::Decryption)
    end
  end

  describe 'admin recovery via reset_two_factor_auth' do
    before :each do
      allow(User).to receive(:two_factor_auth_disabled).and_return(false)
      User.connection.execute("UPDATE users SET otp_secret = 'not-a-valid-cipher' WHERE id = #{@user.id}")
      @user.reload
      @user.otp_secret # trigger the corruption detection
    end

    it 'clears corruption after reset and save' do
      expect(@user.otp_secret_decryption_failed?).to be true

      @user.reset_two_factor_auth
      @user.save!
      @user.reload

      expect(@user.otp_secret).to be_present
      expect(@user.otp_secret_decryption_failed?).to be false
      expect(@user.active_for_authentication?).to be true
    end
  end

  # Related issue: consected/restructure#1015 (Rails 8 upgrade prep) / #1293
  #
  # Advancing config.load_defaults to 7.2 switches ActiveRecord::Encryption's
  # hash_digest_class from SHA1 to SHA256 for deriving non-deterministic
  # encryption keys (otp_secret is non-deterministic - see
  # devise-two-factor's `encrypts :otp_secret`). Without
  # `support_sha1_for_non_deterministic_encryption = true`, any otp_secret
  # value encrypted under the old SHA1-derived key becomes undecryptable,
  # silently breaking 2FA login for every existing user.
  describe 'decrypting otp_secret values encrypted under the legacy SHA1-derived key' do
    def legacy_sha1_key_provider
      key_generator = ActiveRecord::Encryption::KeyGenerator.new(hash_digest_class: OpenSSL::Digest::SHA1)
      ActiveRecord::Encryption::DerivedSecretKeyProvider.new(
        ActiveRecord::Encryption.config.primary_key,
        key_generator: key_generator
      )
    end

    it 'still decrypts correctly now that SHA1 is supported as a previous scheme' do
      legacy_secret = 'JBSWY3DPEHPK3PXP'

      ActiveRecord::Encryption.with_encryption_context(key_provider: legacy_sha1_key_provider) do
        @user.otp_secret = legacy_secret
        @user.save!(validate: false)
      end

      reloaded = User.find(@user.id)

      expect(reloaded.otp_secret_decryption_failed?).to be false
      expect(reloaded.otp_secret).to eq(legacy_secret)
    end
  end

  # Related issue: #1293 - confirms the flip side of the legacy-decryption spec above:
  # a value written today (no context override) must be encrypted with the new SHA256-derived
  # key, not the legacy SHA1 one, since new writes should not depend on the decrypt-only
  # previous scheme.
  describe 'writing a new otp_secret value' do
    def legacy_sha1_key_provider
      key_generator = ActiveRecord::Encryption::KeyGenerator.new(hash_digest_class: OpenSSL::Digest::SHA1)
      ActiveRecord::Encryption::DerivedSecretKeyProvider.new(
        ActiveRecord::Encryption.config.primary_key,
        key_generator: key_generator
      )
    end

    it 'uses the current SHA256-derived key, not the legacy SHA1 one' do
      new_secret = 'KRSXG5CTMVRXEZLU'
      @user.otp_secret = new_secret
      @user.save!(validate: false)

      reloaded = User.find(@user.id)
      expect(reloaded.otp_secret).to eq(new_secret)

      # A context restricted to only the SHA1 key (no SHA256 current scheme, no fallback list)
      # must fail to decrypt the ciphertext, proving it was not encrypted with SHA1.
      # The safe reader (StandardAuthenticationSafeOtp) rescues the Decryption error rather
      # than raising it, so assert via the failure flag instead of expecting a raised error.
      ActiveRecord::Encryption.with_encryption_context(key_provider: legacy_sha1_key_provider) do
        reloaded.reload
        expect(reloaded.otp_secret).to be_nil
        expect(reloaded.otp_secret_decryption_failed?).to be true
      end
    end

    it 'confirms the app-wide hash_digest_class is SHA256' do
      expect(ActiveRecord::Encryption.config.hash_digest_class).to eq(OpenSSL::Digest::SHA256)
    end
  end
end

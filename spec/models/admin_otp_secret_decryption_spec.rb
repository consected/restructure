# frozen_string_literal: true

# Purpose: Verify that an Admin with a corrupted (undecryptable) otp_secret column
# does not raise ActiveRecord::Encryption::Errors::Decryption. Instead, the
# SafeOtp concern should:
#   - return nil from otp_secret
#   - flag otp_secret_decryption_failed? as true
#   - block login via active_for_authentication? returning false
#   - report :otp_secret_invalid as the inactive_message
#   - allow admin recovery via reset_two_factor_auth
#
# Related issue: consected/restructure#1226

require 'rails_helper'

RSpec.describe Admin, 'OTP secret decryption handling' do
  include UserSupport

  before :each do
    @admin, = create_admin
  end

  describe 'when otp_secret is corrupted' do
    before :each do
      Admin.connection.execute("UPDATE admins SET otp_secret = 'not-a-valid-cipher' WHERE id = #{@admin.id}")
      @admin.reload
    end

    it 'returns nil from otp_secret without raising' do
      expect(@admin.otp_secret).to be_nil
    end

    it 'reports the stored secret as corrupt for the admin list, without logging or setting the flag' do
      allow(Rails.logger).to receive(:warn)

      expect(@admin.otp_secret_corrupt?).to be true
      expect(@admin.otp_secret_decryption_failed?).to be false
      expect(Rails.logger).not_to have_received(:warn)
    end

    it 'reports otp_secret_decryption_failed? as true' do
      @admin.otp_secret # trigger the read
      expect(@admin.otp_secret_decryption_failed?).to be true
    end

    it 'blocks authentication without a prior explicit otp_secret read' do
      # active_for_authentication? must prime the flag itself (no manual otp_secret call here)
      expect(@admin.active_for_authentication?).to be false
    end

    it 'returns false from active_for_authentication?' do
      @admin.otp_secret # trigger the read
      expect(@admin.active_for_authentication?).to be false
    end

    it 'returns :otp_secret_invalid from inactive_message' do
      @admin.otp_secret # trigger the read
      expect(@admin.inactive_message).to eq(:otp_secret_invalid)
    end
  end

  describe 'admin recovery via reset_two_factor_auth' do
    before :each do
      Admin.connection.execute("UPDATE admins SET otp_secret = 'not-a-valid-cipher' WHERE id = #{@admin.id}")
      @admin.reload
      @admin.otp_secret # trigger the corruption detection
    end

    it 'clears corruption after reset and save' do
      expect(@admin.otp_secret_decryption_failed?).to be true

      @admin.reset_two_factor_auth
      @admin.save!
      @admin.reload

      expect(@admin.otp_secret).to be_present
      expect(@admin.otp_secret_decryption_failed?).to be false
      expect(@admin.active_for_authentication?).to be true
    end
  end

  describe 'serializing an admin with a valid otp_secret' do
    before :each do
      @admin.current_admin = @admin
      @admin.otp_secret = Admin.generate_otp_secret
      @admin.save!
      @admin.reload
    end

    it 'never includes the secret in as_json, even with force_except' do
      expect(@admin.as_json).not_to have_key('otp_secret')
      expect(@admin.serializable_hash(force_except: [])).not_to have_key('otp_secret')
    end

    it 'does not call the otp_secret reader while serializing' do
      expect(@admin).not_to receive(:otp_secret)

      @admin.as_json
    end
  end

  describe 'when a disabled admin has a corrupted otp_secret' do
    before :each do
      @admin.current_admin = @admin
      @admin.disable!
      Admin.connection.execute("UPDATE admins SET otp_secret = 'not-a-valid-cipher' WHERE id = #{@admin.id}")
      @admin.reload
    end

    it 'reports the disabled account without decrypting or warning' do
      allow(Rails.logger).to receive(:warn)

      expect(@admin.active_for_authentication?).to be false
      expect(@admin.inactive_message).to eq(:account_has_been_disabled)
      expect(@admin.otp_secret).to be_nil
      expect(@admin.otp_secret_decryption_failed?).to be false
      expect(Rails.logger).not_to have_received(:warn)
    end
  end
end

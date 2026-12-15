# frozen_string_literal: true

# These job specs verify that an app type serialized with a batch job is reapplied
# to a GlobalID-restored user instead of relying on the user's mutable profile default.
require 'rails_helper'

RSpec.describe HandleBatchJob, type: :job do
  include ModelSupport

  before do
    @user, = create_user
    @other_app_type = create_app_type(name: "batch-job-app-#{SecureRandom.hex(4)}",
                                      label: 'Batch job app')
  end

  it 'applies the app type to a reloaded user without persisting it' do
    reloaded_user = User.find(@user.id)
    batch_definition = Class.new do
      class << self
        attr_accessor :handler

        def trigger_batch_now(limit:, alt_user:)
          handler.call(limit, alt_user)
        end
      end
    end
    stub_const('NamespaceTestBatchDefinition', batch_definition)
    batch_definition.handler = lambda do |limit, alt_user|
      expect(limit).to be_nil
      expect(alt_user.app_type_id).to eq(@other_app_type.id)
      expect(alt_user.effective_app_type_id).to eq(@other_app_type.id)
    end

    described_class.perform_now('NamespaceTestBatchDefinition', user: reloaded_user, app_type: @other_app_type)

    expect(User.find(@user.id).app_type_id).to eq(@user.app_type_id)
  end
end

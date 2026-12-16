# frozen_string_literal: true

# These job specs verify that queued batch jobs preserve their effective app type
# across GlobalID serialization and reject app types unavailable to the user.
require 'rails_helper'

RSpec.describe HandleBatchJob, type: :job do
  include ModelSupport
  include ActiveJob::TestHelper

  before do
    @user, = create_user
    @other_app_type = create_app_type(name: "batch-job-app-#{SecureRandom.hex(4)}",
                                      label: 'Batch job app')
  end

  def build_batch_definition
    batch_definition = Class.new(ActiveRecord::Base) do
      self.abstract_class = true
      include Dynamic::ImplementationHandler

      class << self
        attr_accessor :handler

        def trigger_batch_now(limit:, alt_user:)
          handler.call(limit, alt_user)
        end
      end
    end

    stub_const('NamespaceTestBatchDefinition', batch_definition)
    batch_definition
  end

  it 'applies the app type to a reloaded user without persisting it' do
    enable_user_app_access(@other_app_type, @user)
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

  it 'preserves the alternate user app type through queued GlobalID serialization' do
    stored_app_type_id = @user.app_type_id
    enable_user_app_access(@other_app_type, @user)
    @user.effective_app_type_id = @other_app_type.id

    batch_definition = build_batch_definition
    batch_definition.handler = lambda do |limit, alt_user|
      expect(limit).to be_nil
      expect(alt_user.id).to eq(@user.id)
      expect(alt_user.app_type_id).to eq(@other_app_type.id)
      expect(alt_user.effective_app_type_id).to eq(@other_app_type.id)
    end

    perform_enqueued_jobs do
      batch_definition.trigger_batch(alt_user: @user)
    end

    expect(User.find(@user.id).app_type_id).to eq(stored_app_type_id)
  end

  it 'raises when the user cannot use the requested app type' do
    batch_definition = build_batch_definition
    batch_definition.handler = ->(*) {}

    expect do
      described_class.perform_now(batch_definition.to_s, user: @user, app_type: @other_app_type.id)
    end.to raise_error(FphsException, /user.*app type/i)
  end
end

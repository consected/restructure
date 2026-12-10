# frozen_string_literal: true

# Verifies the master-template fragment is persisted only after its nested Handlebars
# multi-bundle assembly succeeds, so a transient compile/read failure remains retryable.

require 'rails_helper'

RSpec.describe 'masters/_cache_search_results_template', type: :view do
  let(:cache_key) { "master-template-fragment-spec-#{SecureRandom.hex(6)}" }

  before do
    @perform_caching = Rails.configuration.action_controller.perform_caching
    Rails.configuration.action_controller.perform_caching = true
    allow(view).to receive(:master_templates_skeleton_cache_key).and_return(cache_key)
    allow(view).to receive(:render).and_call_original
    Rails.cache.delete(cache_key)
  end

  after do
    Rails.cache.delete(cache_key)
    Rails.configuration.action_controller.perform_caching = @perform_caching
  end

  it 'serves without caching the rendered fragment when bundle assembly is incomplete' do
    allow(view).to receive(:render).with(partial: 'masters/search_results_template') do
      view.instance_variable_set(:@handlebars_template_bundle_failed, true)
      '<script src="/missing-bundle.js"></script>'
    end

    render partial: 'masters/cache_search_results_template'

    expect(rendered).to include('/missing-bundle.js')
    expect(Rails.cache.exist?(cache_key)).to be false
  end

  it 'caches the rendered fragment after successful bundle assembly' do
    allow(view).to receive(:render).with(partial: 'masters/search_results_template') do
      view.instance_variable_set(:@handlebars_template_bundle_failed, false)
      '<script src="/complete-bundle.js"></script>'
    end

    render partial: 'masters/cache_search_results_template'

    expect(Rails.cache.read(cache_key)).to include('/complete-bundle.js')
  end

  it 'stores nonce placeholders and stamps a cached fragment with the current nonce' do
    allow(view).to receive(:content_security_policy_nonce).and_return('first-session-nonce')
    allow(view).to receive(:render).with(partial: 'masters/search_results_template') do
      view.instance_variable_set(:@handlebars_template_bundle_failed, false)
      '<script nonce="first-session-nonce">first</script>'
    end

    render partial: 'masters/cache_search_results_template'

    cached_fragment = Rails.cache.read(cache_key)
    expect(cached_fragment).to include(MasterTemplates::NonceStamp::PLACEHOLDER)
    expect(cached_fragment).not_to include('first-session-nonce')
    expect(rendered).to include('nonce="first-session-nonce"')

    allow(view).to receive(:content_security_policy_nonce).and_return('second-session-nonce')
    expect(view).not_to receive(:render).with(partial: 'masters/search_results_template')

    render partial: 'masters/cache_search_results_template'

    expect(rendered).to include('nonce="second-session-nonce"')
    expect(rendered).not_to include('first-session-nonce')
  end

  it 'renders without caching when fragment caching is disabled' do
    Rails.configuration.action_controller.perform_caching = false
    allow(view).to receive(:content_security_policy_nonce).and_return('current-session-nonce')
    allow(view).to receive(:render).with(partial: 'masters/search_results_template') do
      '<script nonce="current-session-nonce">current</script>'
    end

    render partial: 'masters/cache_search_results_template'

    expect(rendered).to include('nonce="current-session-nonce"')
    expect(Rails.cache.exist?(cache_key)).to be false
  end
end

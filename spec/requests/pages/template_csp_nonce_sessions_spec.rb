# frozen_string_literal: true

# Verifies Rails-cache nonce restamping and session-scoped browser caching for page templates (issue #1660).
require 'rails_helper'

RSpec.describe 'Pages template CSP nonce isolation (issue #1660)', type: :request do
  include CacheKeyMemoizationSupport
  include ModelSupport
  include TemplateSessionSupport

  before(:all) do
    @user, = create_user
  end

  before do
    @previous_perform_caching = Rails.configuration.action_controller.perform_caching
    @previous_cache_store = Rails.cache
    Rails.configuration.action_controller.perform_caching = true
    Rails.cache = ActiveSupport::Cache::MemoryStore.new
    reset_shared_helper_cache_key_memoization
    sign_in @user

    get '/masters/search'
    expect(response).to have_http_status(:ok)
    @template_token = response.body.match(/_fpa\.state\.template_version\s*=\s*'([a-f0-9]{64})'/)&.[](1)
    expect(@template_token).to be_present
  end

  after do
    Rails.configuration.action_controller.perform_caching = @previous_perform_caching
    Rails.cache = @previous_cache_store
    reset_shared_helper_cache_key_memoization
  end

  def response_policy_nonce(http_response = response)
    http_response.headers['Content-Security-Policy-Report-Only']&.match(/'nonce-([^']+)'/)&.[](1)
  end

  def expect_template_nonces_match_policy(http_response)
    policy_nonce = response_policy_nonce(http_response)
    scripts = http_response.parsed_body.css('script').reject { |script| script['src'].present? }
    inline_nonces = scripts.each_with_object([]) { |script, nonces| nonces << script['nonce'] }

    expect(policy_nonce).to be_present
    expect(inline_nonces).not_to be_empty
    expect(inline_nonces.uniq).to eq([policy_nonce])
    policy_nonce
  end

  it 'restamps cached HTML for each session while retaining a shared placeholder fragment' do
    get template_request_url(@template_token)
    expect(response).to have_http_status(:ok)
    first_nonce = expect_template_nonces_match_policy(response)
    first_etag = response.headers['ETag']
    first_session_key = template_session_key
    cache_key = fresh_master_skeleton_cache_key(@user)
    cached_fragment = Rails.cache.read(cache_key)

    expect(cached_fragment).to include(MasterTemplates::NonceStamp::PLACEHOLDER)
    expect(cached_fragment).not_to include(first_nonce)

    second_nonce = nil
    second_etag = nil
    second_session_key = nil
    open_session do |other_session|
      sign_in @user
      other_session.get '/masters/search'
      expect(other_session.response).to have_http_status(:ok)
      second_session_key = template_session_key_from_page(other_session.response.body)
      other_session.get template_request_url(@template_token, session_key: second_session_key),
                        headers: { 'HTTP_IF_NONE_MATCH' => first_etag }
      expect(other_session.response).to have_http_status(:ok)
      second_nonce = response_policy_nonce(other_session.response)
      scripts = other_session.response.parsed_body.css('script').reject { |script| script['src'].present? }
      inline_nonces = scripts.each_with_object([]) { |script, nonces| nonces << script['nonce'] }
      expect(inline_nonces.uniq).to eq([second_nonce])
      second_etag = other_session.response.headers['ETag']
    end

    expect(second_session_key).not_to eq(first_session_key)
    expect(second_nonce).not_to eq(first_nonce)
    expect(second_etag).not_to eq(first_etag)
    expect(Rails.cache.read(cache_key)).not_to include(second_nonce)
    expect(second_etag).to be_present
  end

  it 'requires a valid string session key before enabling browser caching' do
    get template_request_url(@template_token)
    expect(response).to have_http_status(:ok)
    etag = response.headers['ETag']

    [nil, 'foreign-session-key.value'].each do |session_key|
      url = session_key ? template_request_url(@template_token, session_key:) : "/pages/#{@template_token}/template"
      get url, headers: { 'HTTP_IF_NONE_MATCH' => etag }

      expect(response).to have_http_status(:ok)
      expect(response.headers['Cache-Control']).to include('no-store')
      expect_template_nonces_match_policy(response)
    end

    salt = template_session_salt
    get "/pages/#{@template_token}/template?s[]=#{salt}&s[]=suffix", headers: { 'HTTP_IF_NONE_MATCH' => etag }
    expect(response).to have_http_status(:ok)
    expect(response.headers['Cache-Control']).to include('no-store')
  end

  it 'varies the etag by session key and revalidates a matching key with 304' do
    first_key = template_session_key
    get template_request_url(@template_token, session_key: first_key)
    expect(response).to have_http_status(:ok)
    first_etag = response.headers['ETag']
    expect(response.headers['Cache-Control']).to include('private', 'max-age=3600', 'must-revalidate')

    second_key = "#{template_session_salt}.another"
    get template_request_url(@template_token, session_key: second_key), headers: { 'HTTP_IF_NONE_MATCH' => first_etag }
    expect(response).to have_http_status(:ok)
    second_etag = response.headers['ETag']
    expect(second_etag).not_to eq(first_etag)

    expect(response.headers['Cache-Control']).to include('private')

    get template_request_url(@template_token, session_key: 'foreign-session-key.value'),
        headers: { 'HTTP_IF_NONE_MATCH' => first_etag }
    expect(response).to have_http_status(:ok)
    expect(response.headers['Cache-Control']).to include('no-store')

    get template_request_url(@template_token, session_key: first_key), headers: { 'HTTP_IF_NONE_MATCH' => first_etag }
    expect(response).to have_http_status(:not_modified)
  end
end

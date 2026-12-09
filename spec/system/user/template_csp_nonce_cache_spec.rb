# frozen_string_literal: true

require 'rails_helper'

# Purpose (issue #1660): cached template HTML must not carry a CSP nonce from another session.
#
# Each example signs in, loads the master template, and signs out several times as the same user.
# Every sign-in starts a new session with a new signed-in CSP nonce, so the nonce changes each time.
# On every sign-in the template is fetched twice:
# - through the browser HTTP cache (cache: 'default'), as the app's own template load does
# - directly from the server (cache: 'no-store'), which serves the skeleton from Rails.cache
# Each inline script nonce in a template body must match the CSP nonce of the page for the current session.
#
# Caching is enabled, with a fresh in-memory Rails.cache for each example, because test config disables caching.
describe 'template inline script nonces across repeated sign-ins', js: true, driver: $browser_driver do
  include ModelSupport
  include FeatureSupport

  before(:all) do
    SetupHelper.feature_setup
    change_setting('TwoFactorAuthDisabledForUser', true)
    @user, @user_password = create_user
  end

  before(:each) do
    @previous_perform_caching = Rails.configuration.action_controller.perform_caching
    @previous_cache_store = Rails.cache
    Rails.configuration.action_controller.perform_caching = true
    Rails.cache = ActiveSupport::Cache::MemoryStore.new

    @user = User.find(@user.id)
    @good_email = @user.email
    @good_password = @user_password
  end

  after(:each) do
    Rails.configuration.action_controller.perform_caching = @previous_perform_caching
    Rails.cache = @previous_cache_store
  end

  def sign_in_and_open_search
    login
    visit '/masters/search'
    finish_page_loading
    expect(page).to have_css('body.status-compiled', wait: 30)
  end

  # Fetch a URL from inside the browser with the given fetch cache mode.
  # Returns the Content-Security-Policy-Report-Only header and the response body.
  def browser_fetch(url, cache_mode)
    result = page.evaluate_async_script(<<~JS, url, cache_mode)
      var done = arguments[arguments.length - 1];
      fetch(arguments[0], { credentials: 'same-origin', cache: arguments[1] })
        .then(function (r) {
          return r.text().then(function (body) {
            done({ policy: r.headers.get('Content-Security-Policy-Report-Only') || '', body: body });
          });
        })
        .catch(function (e) { done({ error: e.message }); });
    JS
    raise "fetch of #{url} failed: #{result['error']}" if result['error']

    result
  end

  def policy_nonce(policy)
    policy[/'nonce-([^']+)'/, 1]
  end

  def inline_script_nonces(html)
    Nokogiri::HTML.fragment(html).css('script').reject { |script| script['src'].present? }.map { |script| script['nonce'] }
  end

  def expect_nonces_for_session(html, session_nonce, source)
    nonces = inline_script_nonces(html)
    expect(nonces).not_to be_empty, "#{source}: expected inline scripts in the template body"
    expect(nonces.uniq).to eq([session_nonce]),
                           "#{source}: inline script nonces #{nonces.uniq.inspect} do not match " \
                           "the CSP nonce #{session_nonce.inspect} for the current session"
  end

  it 'serves template bodies whose inline script nonces match the current session on every sign-in', :aggregate_failures do
    # A unique query string keeps this example's browser cache entries apart from other examples.
    # The controller ignores it, so the template version token is unchanged.
    run_id = SecureRandom.hex(6)

    3.times do |cycle|
      sign_in_and_open_search

      template_version = page.evaluate_script('_fpa.state.template_version')
      expect(template_version).to be_present
      template_session_key = page.evaluate_script('_fpa.template_config_session_key()')
      template_url = "/pages/#{template_version}/template?s=#{template_session_key}&spec_run=#{run_id}"

      search_page = browser_fetch('/masters/search', 'no-store')
      session_nonce = policy_nonce(search_page['policy'])
      expect(session_nonce).to be_present, "cycle #{cycle}: no CSP nonce in the search page policy"

      expect_nonces_for_session(browser_fetch(template_url, 'default')['body'], session_nonce, "cycle #{cycle} browser cache")
      expect_nonces_for_session(browser_fetch(template_url, 'no-store')['body'], session_nonce, "cycle #{cycle} Rails.cache")

      logout
    end
  end
end

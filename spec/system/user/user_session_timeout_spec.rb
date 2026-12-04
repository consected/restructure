# frozen_string_literal: true

# Tests for Devise session timeout behavior.
#
# This spec verifies that user sessions correctly expire after the configured
# inactivity timeout period (Settings::UserTimeout).
#
# Run with a short timeout using:
#   app-scripts/test_session_timeout_rspec.sh spec/system/user/user_session_timeout_spec.rb
#
# The timeout examples use a 30-second UserTimeout so they run quickly.
#
# Key regression: CSP violation reports (sent automatically by the browser) were
# resetting the server-side last_request_at via the Warden after_set_user hook.
# The fix ensures CspReportsController prepends devise.skip_trackable so these
# automatic browser requests don't reset the inactivity timer.
#
# Tests cover:
# - Client-side JS timeout value matches server Settings
# - Server-side Devise timedout? logic
# - Session expiry after inactivity with redirect to login
# - Timeout warning alarm before session expires
# - Session refresh via "Continue working" keeps session alive
# - Session warning markup, beep asset, and Continue action are CSP-safe

require 'rails_helper'

describe 'user session timeout', js: true, driver: $browser_driver do
  include ModelSupport
  include FeatureSupport

  let(:short_timeout) { 30.seconds }

  before(:all) do
    change_setting('TwoFactorAuthDisabledForUser', true)
    change_setting('AllowUsersToRegister', false)
    Rails.application.reload_routes!
    Rails.application.routes_reloader.reload!

    SetupHelper.feature_setup

    @user, @good_password = create_user
    @good_email = @user.email
  end

  it 'reports the correct timeout value to the client-side JS' do
    login
    finish_page_loading

    timeout_value = page.evaluate_script('_fpa.status.session && _fpa.status.session.timeout')
    expected_timeout = Settings::UserTimeout.to_i

    expect(timeout_value).to eq(expected_timeout),
                             "Expected client-side timeout to be #{expected_timeout}s " \
                             "(Settings::UserTimeout), got #{timeout_value}s"
  end

  it 'confirms Devise server-side timedout? matches the Settings value' do
    user = User.find(@user.id)
    expected = Settings::UserTimeout

    expect(user.timeout_in).to eq(expected),
                               'User#timeout_in should equal Settings::UserTimeout. ' \
                               "Got #{user.timeout_in.inspect}, expected #{expected.inspect}"

    # A time just before the timeout should NOT be timed out
    barely_within = (expected.to_i - 1).seconds.ago
    expect(user.timedout?(barely_within)).to be(false),
                                             "User should NOT be timed out #{expected.to_i - 1}s ago"

    # A time just after the timeout SHOULD be timed out
    just_past = (expected.to_i + 1).seconds.ago
    expect(user.timedout?(just_past)).to be(true),
                                         "User SHOULD be timed out #{expected.to_i + 1}s ago"
  end

  it 'times out the session after inactivity and redirects to login' do
    change_setting('UserTimeout', short_timeout)
    login
    finish_page_loading

    # Disable the client-side JS timer so we can test server-side timeout independently.
    # The JS timer would also redirect but we want to confirm the server enforces it.
    page.execute_script(<<~JS)
      _fpa.status.session.is_counting = false;
      _fpa.status.session.has_ticked = true;
    JS

    # Wait for the server-side timeout to expire
    server_timeout = Settings::UserTimeout.to_i
    wait_time = server_timeout + 10

    sleep wait_time

    # Now try to access a protected page — server should detect expired session
    visit '/masters/search'

    # After timeout, user should be redirected to login page
    expect(page).to have_css('#new_user', wait: 10),
                    "Expected login form after #{wait_time}s inactivity " \
                    "(timeout=#{server_timeout}s). Current URL: #{current_url}"
    expect(current_path).to eq('/users/sign_in')
  end

  it 'shows a timeout warning alarm before session expires' do
    change_setting('UserTimeout', short_timeout)
    login
    finish_page_loading

    alarm_time = page.evaluate_script('_fpa.status.session.alarm_time')
    default_timeout = page.evaluate_script('_fpa.status.session.default_timeout')

    # Wait until alarm should trigger
    alarm_wait = (default_timeout - alarm_time).ceil + 2
    sleep alarm_wait

    expect(page).to have_css('.flash .alert-warning', wait: 5),
                    'Expected timeout warning flash message to appear'
    expect(find('.flash .alert-warning').text).to include('session will time out')
  end

  it 'renders the session warning Continue link without inline event handlers' do
    change_setting('UserTimeout', short_timeout)
    login
    finish_page_loading
    trigger_session_warning

    expect(page).to have_css('.flash .alert-warning', wait: 5)
    expect(page).to have_css('a[href="/pages/version.json"]', text: 'Continue working')
    expect(page).to have_no_css('a[href="/pages/version.json"][onclick]')
    expect(page).to have_css('a.session-warning-continue', text: 'Continue working')
  end

  it 'produces no CSP violations when the session warning appears' do
    change_setting('UserTimeout', short_timeout)
    login
    finish_page_loading
    setup_browser_console_capture
    page.execute_script("window.localStorage.removeItem('beep_last_reset')")

    trigger_session_warning
    expect(page).to have_css('.flash .alert-warning', wait: 5)
    within('.flash .alert-warning') do
      click_link 'Continue working'
    end
    page.evaluate_async_script('var done = arguments[0]; setTimeout(done, 300);')

    directives = get_browser_console_logs[:csp_violations].pluck('violatedDirective')
    expect(directives).not_to include('script-src-attr')
    expect(directives).not_to include('media-src')
  end

  it 'serves the session warning beep as a same-origin WAV file' do
    login
    finish_page_loading

    response = page.evaluate_async_script(<<~JS)
      var done = arguments[0];
      fetch('/sounds/session-warning-beep.wav')
        .then(function(response) {
          return response.arrayBuffer().then(function(buffer) {
            var bytes = new Uint8Array(buffer);
            done({
              status: response.status,
              header: String.fromCharCode.apply(null, bytes.slice(0, 4))
            });
          });
        })
        .catch(function(error) { done({ error: error.message }); });
    JS

    expect(response['status']).to eq(200)
    expect(response['header']).to eq('RIFF')
  end

  it 'clears the session warning without navigating when Continue is clicked' do
    change_setting('UserTimeout', short_timeout)
    login
    finish_page_loading
    trigger_session_warning

    expect(page).to have_css('.flash .alert-warning', wait: 5)
    page_url = current_url
    last_reset_before = page.evaluate_script("window.localStorage.getItem('session_last_reset')").to_f
    within('.flash .alert-warning') do
      click_link 'Continue working'
    end

    expect(page).to have_no_css('.flash .alert-warning', wait: 5)
    expect(current_url).to eq(page_url)
    expect(page.evaluate_script("window.localStorage.getItem('session_last_reset')").to_f).to be > last_reset_before
  end

  it 'keeps the session alive when the user clicks Continue Working' do
    change_setting('UserTimeout', short_timeout)
    login
    finish_page_loading

    alarm_time = page.evaluate_script('_fpa.status.session.alarm_time')
    default_timeout = page.evaluate_script('_fpa.status.session.default_timeout')
    alarm_wait = (default_timeout - alarm_time).ceil + 2

    sleep alarm_wait

    # Alarm should be showing
    expect(page).to have_css('.flash .alert-warning', wait: 5),
                    'Expected timeout warning to appear'

    # Click "Continue working" to refresh the session
    within '.flash .alert-warning' do
      click_link 'Continue working'
    end

    sleep 2

    # Session should still be active
    expect(user_logged_in?).to be(true),
                               'User should still be logged in after clicking Continue Working'

    # Wait past half the timeout to verify session was extended
    half_timeout = (Settings::UserTimeout.to_i / 2).ceil
    sleep half_timeout

    visit '/masters/search'
    expect(user_logged_in?).to be(true),
                               'User should still be logged in after session refresh'

    # Now wait for the page to time out
    server_timeout = Settings::UserTimeout.to_i
    wait_time = server_timeout + 10

    sleep wait_time

    # Now try to access a protected page — server should detect expired session
    visit '/masters/search'

    # After timeout, user should be redirected to login page
    expect(page).to have_css('#new_user', wait: 10),
                    "Expected login form after #{wait_time}s inactivity " \
                    "(timeout=#{server_timeout}s). Current URL: #{current_url}"
    expect(current_path).to eq('/users/sign_in')
  end

  def trigger_session_warning
    page.execute_script(<<~JS)
      var session = _fpa.status.session;
      window.localStorage.setItem(
        'session_last_reset',
        String(Math.floor(session.time_now() - (session.default_timeout - session.alarm_time + 1)))
      );
      session.has_ticked = true;
      session.count_down();
    JS
  end

  after(:all) do
    # Clean up
    change_setting('UserTimeout', 30.minutes) # Set timeout back to 30 minutes
  end
end

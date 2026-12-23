/**
 * Purpose: verify that resetting the client session timer clears its own timeout warning,
 * and only clears flash notices when a warning is showing.
 */
describe('session timer reset', function () {
  function session_with_alarm(alarmed) {
    var session = Object.create(_fpa.session.prototype);
    session.alarmed = alarmed;
    return session;
  }

  it('clears the timeout warning when the timer is reset', function () {
    spyOn(_fpa, 'clear_flash_notices');
    var session = session_with_alarm(true);

    session.reset_timeout();

    expect(_fpa.clear_flash_notices).toHaveBeenCalled();
    expect(session.alarmed).toBeNull();
  });

  it('leaves other notices alone when no warning is showing', function () {
    spyOn(_fpa, 'clear_flash_notices');

    session_with_alarm(null).reset_timeout();

    expect(_fpa.clear_flash_notices).not.toHaveBeenCalled();
  });
});

//= require app/_fpa.js

// These specs verify AJAX error notices, including the CSP-safe refresh link
// shown when a validation response has no message body.

describe('_fpa AJAX error handling', function () {
  var ajaxSelector = "form[data-remote='true'], a, btn";
  var originalRemotesSetup;
  var $form;
  var $flash;

  beforeEach(function () {
    originalRemotesSetup = _fpa.state.remotes_setup;
    _fpa.state.remotes_setup = false;
    $form = $('<form data-remote="true" class="ajax-running"></form>').appendTo('body');
    $flash = $('<div class="flash js-test-flash"></div>').appendTo('body');

    spyOn(_fpa.form_utils, 'set_field_errors');
    spyOn(_fpa, 'flash_notice');
    spyOn(_fpa.postprocessors, 'after_error');

    _fpa.handle_remotes();
  });

  afterEach(function () {
    $(document).off('click ajax:before ajax:beforeSend ajax:success ajax:error', ajaxSelector);
    $form.remove();
    $flash.remove();
    _fpa.state.remotes_setup = originalRemotesSetup;
  });

  it('uses the form-error path for a forbidden AJAX response', function () {
    var responseJson = { message: ['The authenticity token is invalid.'] };
    var xhr = {
      status: 403,
      responseJSON: responseJson,
      responseText: JSON.stringify(responseJson),
      getResponseHeader: function (header) {
        return header === 'X-ReStructure-Error' ? 'invalid-authenticity-token' : null;
      }
    };

    $form.trigger('ajax:error', [xhr, 'error', 'Forbidden']);

    expect(_fpa.form_utils.set_field_errors).toHaveBeenCalledWith(jasmine.anything(), responseJson);
    expect(_fpa.flash_notice).toHaveBeenCalledWith(jasmine.stringMatching('Could not complete action:'), 'warning');
  });

  it('uses the forbidden message for a generic forbidden AJAX response', function () {
    var xhr = {
      status: 403,
      responseText: ''
    };

    $form.trigger('ajax:error', [xhr, 'error', 'Forbidden']);

    expect(_fpa.form_utils.set_field_errors).not.toHaveBeenCalled();
    expect(_fpa.flash_notice).toHaveBeenCalledWith(
      'Forbidden access to the requested resource. Please refresh the page and try again.',
      'danger'
    );
  });

  it('binds refresh behavior without an inline handler for an empty validation response', function () {
    _fpa.flash_notice.and.callThrough();
    var xhr = {
      status: 422,
      responseText: ''
    };

    $form.trigger('ajax:error', [xhr, 'error', 'Unprocessable Entity']);

    var $refreshLink = $flash.find('.alert-warning a');
    expect($refreshLink.attr('onclick')).toBeUndefined();
    expect($refreshLink.hasClass('flash-refresh-page')).toBe(true);
    // The click is not triggered, since it would reload the Jasmine runner. $._data is jQuery's internal event store.
    var clickHandlers = ($._data($refreshLink[0], 'events') || {}).click || [];
    expect(clickHandlers.length).toBe(1);
  });

  it('does not add the refresh link when the validation response has a message body', function () {
    _fpa.flash_notice.and.callThrough();
    var xhr = {
      status: 422,
      responseText: '<div>Name is required</div>'
    };

    $form.trigger('ajax:error', [xhr, 'error', 'Unprocessable Entity']);

    expect($flash.find('a.flash-refresh-page').length).toBe(0);
    expect($flash.find('.alert-warning').text()).toContain('Name is required');
  });
});

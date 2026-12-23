//= require app/_fpa.js
//= require app/_fpa_loaded_message_notifications.js

// Verifies the admin message notifications list sets the iframe srcdoc for every message (#1689).
// A message with missing or empty content must not stop the remaining messages from being loaded.
describe('message notifications loaded', function () {
  beforeEach(function () {
    $('body').append(
      '<div id="list_item_ids">[1, 2, 3]</div>' +
      '<iframe id="message-iframe-1"></iframe>' +
      '<div id="message-content-2"></div>' +
      '<iframe id="message-iframe-2"></iframe>' +
      '<div id="message-content-3"><p>Third message</p></div>' +
      '<iframe id="message-iframe-3"></iframe>'
    );
  });

  afterEach(function () {
    $('#list_item_ids, #message-iframe-1, #message-content-2, #message-iframe-2, #message-content-3, #message-iframe-3').remove();
  });

  it('sets srcdoc for later messages when earlier messages have no content', function () {
    _fpa.loaded.message_notifications();

    expect($('#message-iframe-3').attr('srcdoc')).toEqual('<p>Third message</p>');
    expect($('#message-iframe-3').hasClass('if-mn-status-complete')).toBe(true);
  });
});

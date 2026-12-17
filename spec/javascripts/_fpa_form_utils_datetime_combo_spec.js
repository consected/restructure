/**
 * Purpose: verify the date/time combo field (.field-datetime-combo) builds the hidden value submitted to the server.
 * - Issue #1688: the locale formatted date entry must be converted to ISO, whatever the user's date format preference,
 *   otherwise the server can not parse it and the value is lost.
 * - Issue #760: the date and time must be kept as entered, sent as an ISO 8601 UTC timestamp with a 24 hour time,
 *   and not shifted by the browser time zone.
 */
describe('datetime combo hidden value for Issues #1688 and #760', function () {
  var $block;
  var originalDefaultZone;
  var originalNow;

  function setup(date_format, date, time) {
    _fpa.state.current_user_preference = {
      date_format: date_format,
      date_time_format: 'mm/dd/yyyy hh:mm am/pm',
      time_format: 'hh:mm am/pm',
      timezone_iana: 'America/New_York',
      timezone: 'Eastern Time (US & Canada)'
    };
    $block = $(
      '<div><span class="field-datetime-combo">' +
        '<input type="hidden" name="completed_at">' +
        '<input type="text" class="date-entry">' +
        '<input type="text" class="time-entry">' +
        '</span></div>'
    );
    $('body').append($block);
    _fpa.form_utils.setup_datepickers($block);
    $block.find('.date-entry').val(date).trigger('change');
    $block.find('.time-entry').val(time).trigger('change');
    return $block.find('input[type="hidden"]').val();
  }

  beforeEach(function () {
    originalDefaultZone = luxon.Settings.defaultZone;
    originalNow = luxon.Settings.now;
  });

  afterEach(function () {
    luxon.Settings.defaultZone = originalDefaultZone;
    luxon.Settings.now = originalNow;
    if ($block) $block.remove();
  });

  it('converts an mm/dd/yyyy date to ISO and converts the time to 24 hours', function () {
    expect(setup('mm/dd/yyyy', '12/16/2026', '10:00 am')).toEqual('2026-12-16T10:00Z');
  });

  it('converts a dd/mm/yyyy date to ISO, so the day and month are not swapped', function () {
    expect(setup('dd/mm/yyyy', '03/04/2026', '10:00 am')).toEqual('2026-04-03T10:00Z');
  });

  it('accepts a 24 hour time, dropping any seconds', function () {
    expect(setup('dd/mm/yyyy', '16/12/2026', '23:30')).toEqual('2026-12-16T23:30Z');
    expect(setup('dd/mm/yyyy', '16/12/2026', '07:05:09')).toEqual('2026-12-16T07:05Z');
  });

  it('converts midday and midnight correctly', function () {
    expect(setup('mm/dd/yyyy', '12/16/2026', '12:00 pm')).toEqual('2026-12-16T12:00Z');
    expect(setup('mm/dd/yyyy', '12/16/2026', '12:00 AM')).toEqual('2026-12-16T00:00Z');
  });

  it('does not shift the date or time with a browser time zone far east of UTC', function () {
    luxon.Settings.defaultZone = 'Asia/Tokyo';
    expect(setup('mm/dd/yyyy', '07/01/2026', '12:30 am')).toEqual('2026-07-01T00:30Z');
  });

  it('does not shift the date or time with a browser time zone west of UTC', function () {
    luxon.Settings.defaultZone = 'America/Los_Angeles';
    expect(setup('mm/dd/yyyy', '07/01/2026', '11:30 pm')).toEqual('2026-07-01T23:30Z');
  });

  it('is not affected by a daylight saving gap in the browser time zone today', function () {
    luxon.Settings.defaultZone = 'America/New_York';
    luxon.Settings.now = function () {
      return new Date('2026-03-08T12:00Z').getTime();
    };
    expect(setup('mm/dd/yyyy', '12/16/2026', '2:30 am')).toEqual('2026-12-16T02:30Z');
  });

  it('keeps the entered text for a time that can not be parsed', function () {
    expect(setup('mm/dd/yyyy', '12/16/2026', 'noon')).toEqual('2026-12-16 noon UTC');
  });

  it('sends only the ISO date when there is no time', function () {
    expect(setup('mm/dd/yyyy', '12/16/2026', '')).toEqual('2026-12-16');
  });

  it('sends an empty value when there is no date', function () {
    expect(setup('mm/dd/yyyy', '', '10:00 am')).toEqual('');
  });

  it('leaves an incomplete date unchanged rather than inventing a date', function () {
    expect(setup('mm/dd/yyyy', '12/16', '')).toEqual('12/16');
  });
});

// Whatever the user's date preference, browser time zone and browser locale, entering 2 May 2027 at 2:15pm
// must always give 2027-05-02T14:15Z.
describe('datetime combo hidden value across preferences, time zones and locales', function () {
  var originalZone, originalLocale;
  var zones = ['America/New_York', 'Europe/London', 'Asia/Tokyo'];
  var locales = ['en-US', 'en-GB', 'ja-JP', 'ar-EG', 'th-TH-u-ca-buddhist', 'es-ES'];
  var prefs = [
    { date_format: 'mm/dd/yyyy', date: '05/02/2027' },
    { date_format: 'dd/mm/yyyy', date: '02/05/2027' }
  ];
  var times = ['2:15 PM', '14:15'];

  beforeEach(function () {
    originalZone = luxon.Settings.defaultZone;
    originalLocale = luxon.Settings.defaultLocale;
  });

  afterEach(function () {
    luxon.Settings.defaultZone = originalZone;
    luxon.Settings.defaultLocale = originalLocale;
  });

  zones.forEach(function (zone) {
    locales.forEach(function (locale) {
      prefs.forEach(function (pref) {
        times.forEach(function (time) {
          it(`${zone} ${locale} ${pref.date_format} ${time}`, function () {
            luxon.Settings.defaultZone = zone;
            luxon.Settings.defaultLocale = locale;
            _fpa.state.current_user_preference = { date_format: pref.date_format };
            var $b = $('<div><span class="field-datetime-combo"><input type="hidden"><input type="text" class="date-entry"><input type="text" class="time-entry"></span></div>');
            $('body').append($b);
            _fpa.form_utils.setup_datepickers($b);
            $b.find('.date-entry').val(pref.date).trigger('change');
            $b.find('.time-entry').val(time).trigger('change');
            var v = $b.find('input[type="hidden"]').val();
            $b.remove();
            expect(v).toEqual('2027-05-02T14:15Z');
          });
        });
      });
    });
  });
});

// The time dropdown (combo or standalone *_time field) shows times in the user's time format preference,
// and a standalone time field posts whatever is shown.
describe('time-entry dropdown format follows the user time format preference', function () {
  var $block;

  function setup(time_format) {
    _fpa.state.current_user_preference = { date_format: 'mm/dd/yyyy', time_format: time_format };
    $block = $('<div><input type="text" class="time-entry"></div>');
    $('body').append($block);
    _fpa.form_utils.mask_inputs($block);
    return $block.find('.time-entry');
  }

  afterEach(function () {
    if ($block) $block.remove();
  });

  function label_for_1415($t) {
    return $t.data('TimePicker').format(new Date(2027, 4, 2, 14, 15));
  }

  it('uses am/pm labels for the am/pm preference', function () {
    expect(label_for_1415(setup('hh:mm am/pm'))).toEqual('2:15 PM');
  });

  it('uses 24 hour labels for the 24h preference', function () {
    expect(label_for_1415(setup('24h:mm'))).toEqual('14:15');
  });
});

// A standalone *_time field is shown in the user's format but must be submitted as 24 hour HH:mm.
describe('standalone time-entry field is submitted as 24 hour time', function () {
  var $form;

  function submit_value(time_format, shown, combo) {
    _fpa.state.current_user_preference = { date_format: 'mm/dd/yyyy', time_format: time_format };
    var input = '<input type="text" class="time-entry" name="a_time">';
    $form = $('<form>' + (combo ? '<span class="field-datetime-combo">' + input + '</span>' : input) + '</form>');
    $('body').append($form);
    $form.find('.time-entry').val(shown);
    _fpa.form_utils.on_form_submit($form);
    return $form.find('.time-entry').val();
  }

  afterEach(function () {
    if ($form) $form.remove();
  });

  it('converts a time shown in am/pm format', function () {
    expect(submit_value('hh:mm am/pm', '1:15 PM')).toEqual('13:15');
    expect(submit_value('hh:mm am/pm', '12:05 AM')).toEqual('00:05');
  });

  it('keeps a time already in 24 hour format', function () {
    expect(submit_value('24h:mm', '13:15')).toEqual('13:15');
  });

  it('leaves an empty or unparseable value alone', function () {
    expect(submit_value('24h:mm', '')).toEqual('');
    expect(submit_value('24h:mm', 'noon')).toEqual('noon');
  });

  it('does not touch the time input inside a datetime combo', function () {
    expect(submit_value('hh:mm am/pm', '1:15 PM', true)).toEqual('1:15 PM');
  });
});

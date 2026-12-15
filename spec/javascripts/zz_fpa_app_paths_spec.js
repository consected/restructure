//= require app/_fpa.js
//= require app/_fpa_app_paths.js

/**
 * Verifies app namespace URL helpers and client-side URL normalization so UI
 * navigation and requests remain within the active app type.
 */
describe('app namespace paths', function () {
  var originalPath;

  beforeEach(function () {
    originalPath = window.location.pathname + window.location.search + window.location.hash;
    window.history.pushState({}, '', '/app_types/study-info/masters/search');
  });

  afterEach(function () {
    window.history.pushState({}, '', originalPath);
  });

  it('reads the namespace from the current pathname', function () {
    expect(_fpa.current_app_namespace()).toBe('/app_types/study-info');

    window.history.pushState({}, '', '/masters/search');
    expect(_fpa.current_app_namespace()).toBe('');
  });

  it('preserves percent-encoded app type names while rewriting and relativizing paths', function () {
    window.history.pushState({}, '', '/app_types/test%20esign/masters/search');

    expect(_fpa.current_app_namespace()).toBe('/app_types/test%20esign');
    expect(_fpa.app_path('/masters/search')).toBe('/app_types/test%20esign/masters/search');
    expect(_fpa.app_path('/app_types/test%20esign/reports')).toBe('/app_types/test%20esign/reports');
    expect(_fpa.app_relative_path('/app_types/test%20esign/content/help.md'))
      .toBe('/content/help.md');
  });

  it('adds the current namespace once and preserves query strings and fragments', function () {
    expect(_fpa.app_path('/reports/summary?sort=name#results'))
      .toBe('/app_types/study-info/reports/summary?sort=name#results');
    expect(_fpa.app_path('/app_types/study-info/reports/summary'))
      .toBe('/app_types/study-info/reports/summary');
  });

  it('does not rewrite external, fragment, or executable URLs', function () {
    [
      'https://example.test/reports',
      '//example.test/reports',
      '#results',
      'javascript:alert(1)',
      'mailto:support@example.test',
      'data:text/plain,hello'
    ].forEach(function (path) {
      expect(_fpa.app_path(path)).toBe(path);
    });
  });

  it('leaves shared endpoints unprefixed', function () {
    [
      '/admin/users',
      '/admins/sign_in',
      '/users/sign_in',
      '/mfa/step1.json',
      '/assets/application.js',
      '/packs/application.js',
      '/client_logs',
      '/csp-violation-report-endpoint',
      '/healthz',
      '/pages/version.json',
      '/favicon.ico',
      '/sounds/session-warning-beep.wav',
      '/handlebars-test/gen-abc123/templates/x.js',
      '/robots.txt',
      '/child_error_reporter'
    ].forEach(function (path) {
      expect(_fpa.app_path(path)).toBe(path);
    });
  });

  it('strips only the current namespace from paths being inspected', function () {
    expect(_fpa.app_relative_path('/app_types/study-info/content/help.md?display=1'))
      .toBe('/content/help.md?display=1');
    expect(_fpa.app_relative_path('/reports/summary')).toBe('/reports/summary');
  });

  it('normalizes links, rendered form actions, and AJAX request URLs', function () {
    var $container = $('<div><a href="/masters/12">master</a><form action="/reports/12"></form></div>');

    _fpa.app_paths.normalize_rendered_paths($container);
    expect($container.find('a').attr('href')).toBe('/app_types/study-info/masters/12');
    expect($container.find('form').attr('action')).toBe('/app_types/study-info/reports/12');

    var options = { url: '/masters/12.json' };
    _fpa.app_paths.prefilter_ajax_options(options);
    expect(options.url).toBe('/app_types/study-info/masters/12.json');
  });

  it('rewrites links on mousedown so opening them in another tab retains the namespace', function () {
    var $link = $('<a href="/masters/12">master</a>').appendTo(document.body);

    $link.trigger('mousedown');

    expect($link.attr('href')).toBe('/app_types/study-info/masters/12');
    $link.remove();
  });
});

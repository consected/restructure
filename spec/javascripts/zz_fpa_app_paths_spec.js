//= require app/_fpa.js
//= require app/_fpa_app_paths.js

/**
 * Verifies app namespace URL helpers and client-side URL normalization so UI
 * navigation and requests remain within the active app type.
 */
describe('app namespace paths', function () {
  var originalPath;
  var originalUnscopedPaths;

  beforeEach(function () {
    originalPath = window.location.pathname + window.location.search + window.location.hash;
    originalUnscopedPaths = _fpa.state.app_type_unscoped_paths;
    _fpa.state.app_type_unscoped_paths = {
      prefixes: ['/admin', '/users', '/favicon.png'],
      patterns: [
        '^/handlebars-[^/]+(/|$(?![\\s\\S]))',
        '^/app_version(\\.\\w+)?$(?![\\s\\S])',
        '^/pages/version(\\.\\w+)?$(?![\\s\\S])'
      ]
    };
    window.history.pushState({}, '', '/app_types/study-info/masters/search');
  });

  afterEach(function () {
    window.history.pushState({}, '', originalPath);
    if (originalUnscopedPaths === undefined) {
      delete _fpa.state.app_type_unscoped_paths;
    } else {
      _fpa.state.app_type_unscoped_paths = originalUnscopedPaths;
    }
  });

  it('reads the namespace from the current pathname', function () {
    expect(_fpa.app_paths.current_app_namespace()).toBe('/app_types/study-info');

    window.history.pushState({}, '', '/masters/search');
    expect(_fpa.app_paths.current_app_namespace()).toBe('');
  });

  it('preserves percent-encoded app type names while rewriting and relativizing paths', function () {
    window.history.pushState({}, '', '/app_types/test%20esign/masters/search');

    expect(_fpa.app_paths.current_app_namespace()).toBe('/app_types/test%20esign');
    expect(_fpa.app_paths.app_path('/masters/search')).toBe('/app_types/test%20esign/masters/search');
    expect(_fpa.app_paths.app_path('/app_types/test%20esign/reports')).toBe('/app_types/test%20esign/reports');
    expect(_fpa.app_paths.app_relative_path('/app_types/test%20esign/content/help.md'))
      .toBe('/content/help.md');
  });

  it('adds the current namespace once and preserves query strings and fragments', function () {
    expect(_fpa.app_paths.app_path('/reports/summary?sort=name#results'))
      .toBe('/app_types/study-info/reports/summary?sort=name#results');
    expect(_fpa.app_paths.app_path('/app_types/study-info/reports/summary'))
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
      expect(_fpa.app_paths.app_path(path)).toBe(path);
    });
  });

  it('uses the server-provided prefixes and patterns for unscoped paths', function () {
    [
      '/admin/home',
      '/admin/users',
      '/users/sign_in',
      '/favicon.png',
      '/app_version.json',
      '/pages/version.json',
      '/handlebars-test/gen-abc123/templates/x.js'
    ].forEach(function (path) {
      expect(_fpa.app_paths.app_path(path)).toBe(path);
    });
  });

  it('prefixes formerly duplicated or removed paths when not in the server configuration', function () {
    [
      '/admins/sign_in',
      '/mfa/step1.json',
      '/assets/application.js',
      '/packs/application.js',
      '/client_logs',
      '/csp-violation-report-endpoint',
      '/health',
      '/favicon.ico',
      '/sounds/session-warning-beep.wav',
      '/robots.txt',
      '/child_error_reporter'
    ].forEach(function (path) {
      expect(_fpa.app_paths.app_path(path)).toBe('/app_types/study-info' + path);
    });
  });

  it('prefixes every absolute path without a server configuration and does not throw', function () {
    delete _fpa.state.app_type_unscoped_paths;

    [
      '/users/sign_in',
      '/app_version.json',
      '/pages/version.json',
      '/handlebars-test/templates/x.js',
      '/reports/summary'
    ].forEach(function (path) {
      expect(_fpa.app_paths.app_path(path)).toBe('/app_types/study-info' + path);
    });
  });

  it('uses strict end anchors matching the server paths', function () {
    expect(_fpa.app_paths.app_path('/pages/version\n')).toBe('/app_types/study-info/pages/version\n');
  });

  it('strips only the current namespace from paths being inspected', function () {
    expect(_fpa.app_paths.app_relative_path('/app_types/study-info/content/help.md?display=1'))
      .toBe('/content/help.md?display=1');
    expect(_fpa.app_paths.app_relative_path('/reports/summary')).toBe('/reports/summary');
  });

  it('exposes unscoped matching and keeps the configured paths lazy', function () {
    expect(_fpa.app_paths.is_unscoped('/users/sign_in')).toBe(true);

    _fpa.state.app_type_unscoped_paths = { prefixes: ['/reports'], patterns: [] };
    expect(_fpa.app_paths.is_unscoped('/reports/summary')).toBe(true);
    expect(_fpa.app_paths.is_unscoped('/users/sign_in')).toBe(false);
  });

  it('provides the path helpers only through app_paths', function () {
    expect(_fpa.current_app_namespace).toBeUndefined();
    expect(_fpa.app_path).toBeUndefined();
    expect(_fpa.app_relative_path).toBeUndefined();
    expect(Handlebars.helpers.app_path('/masters/search'))
      .toBe('/app_types/study-info/masters/search');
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

  it('sets up namespaced link and AJAX handlers idempotently', function () {
    _fpa.app_paths.setup();
    _fpa.app_paths.setup();

    var $link = $('<a href="/masters/12">master</a>').appendTo(document.body);
    $link.trigger('mousedown');

    expect($link.attr('href')).toBe('/app_types/study-info/masters/12');

    var beforeSendCalled = false;
    $.ajax({
      url: '/masters/12.json',
      beforeSend: function (_xhr, settings) {
        beforeSendCalled = true;
        expect(settings.url.indexOf('/app_types/study-info/masters/12.json')).toBe(0);
        return false;
      }
    });
    expect(beforeSendCalled).toBe(true);
    $link.remove();
  });
});

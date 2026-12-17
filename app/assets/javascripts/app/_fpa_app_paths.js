var app_type_namespace_pattern = /^\/app_types\/[^/]+(?=\/|$)/;
var app_type_unscoped_matcher = (function () {
  var cached_config = null;
  var cached_patterns = [];

  return function (path) {
    var config = _fpa.state && _fpa.state.app_type_unscoped_paths;
    if (!config || typeof config !== 'object') return false;

    if (config !== cached_config) {
      cached_config = config;
      cached_patterns = [];
      (Array.isArray(config.patterns) ? config.patterns : []).forEach(function (source) {
        if (typeof source !== 'string') return;
        try {
          cached_patterns.push(new RegExp(source));
        } catch (_error) {
          // Ignore invalid client configuration rather than breaking navigation.
        }
      });
    }

    var prefixes = Array.isArray(config.prefixes) ? config.prefixes : [];
    var matches_prefix = prefixes.some(function (prefix) {
      return typeof prefix === 'string' &&
        (path === prefix || path.indexOf(prefix + '/') === 0);
    });

    return matches_prefix || cached_patterns.some(function (pattern) {
      return pattern.test(path);
    });
  };
}());

_fpa.current_app_namespace = function () {
  var match = app_type_namespace_pattern.exec(window.location.pathname || '');
  return match ? match[0] : '';
};

_fpa.app_path = function (path) {
  if (typeof path !== 'string' || path.length === 0) return path;
  if (path.charAt(0) === '#' || path.indexOf('//') === 0) return path;

  var current_namespace = _fpa.current_app_namespace();
  if (!current_namespace) return path;

  var path_to_rewrite = path;
  var absolute_url = null;
  if (/^[a-z][a-z0-9+.-]*:/i.test(path)) {
    try {
      absolute_url = new URL(path, window.location.href);
      if (absolute_url.origin !== window.location.origin) return path;
      path_to_rewrite = absolute_url.pathname + absolute_url.search + absolute_url.hash;
    } catch (_error) {
      return path;
    }
  }

  var path_only = path_to_rewrite.split(/[?#]/, 1)[0];
  if (app_type_unscoped_matcher(path_only) || app_type_namespace_pattern.test(path_only)) return path;

  if (absolute_url) {
    absolute_url.pathname = current_namespace + absolute_url.pathname;
    return absolute_url.toString();
  }

  return path_to_rewrite.charAt(0) === '/' ? current_namespace + path_to_rewrite : path;
};

_fpa.app_relative_path = function (path) {
  if (typeof path !== 'string') return path;

  if (/^https?:/i.test(path)) {
    try {
      var absolute_url = new URL(path, window.location.href);
      if (absolute_url.origin !== window.location.origin) return path;
      path = absolute_url.pathname + absolute_url.search + absolute_url.hash;
    } catch (_error) {
      return path;
    }
  }

  var namespace = _fpa.current_app_namespace();
  if (!namespace || path.indexOf(namespace) !== 0) return path;

  var next_character = path.charAt(namespace.length);
  if (next_character && next_character !== '/' && next_character !== '?' && next_character !== '#') return path;

  var relative_path = path.slice(namespace.length);
  if (!relative_path || relative_path.charAt(0) === '?' || relative_path.charAt(0) === '#') {
    return '/' + relative_path;
  }
  return relative_path;
};

_fpa.app_paths = {
  normalize_rendered_paths: function (root) {
    var $root = $(root || document);
    var $links = $root.filter('a[href^="/"]').add($root.find('a[href^="/"]'));
    var $forms = $root.filter('form[action^="/"]').add($root.find('form[action^="/"]'));

    $links.each(function () {
      $(this).attr('href', _fpa.app_path($(this).attr('href')));
    });

    $forms.each(function () {
      $(this).attr('action', _fpa.app_path($(this).attr('action')));
    });
  },

  prefilter_ajax_options: function (options) {
    if (options && typeof options.url === 'string') {
      options.url = _fpa.app_path(options.url);
    }
  }
};

$(document)
  .off('.fpaAppPaths')
  .on('click.fpaAppPaths mousedown.fpaAppPaths contextmenu.fpaAppPaths', 'a[href^="/"]', function () {
    var href = $(this).attr('href');
    var app_href = _fpa.app_path(href);
    if (app_href !== href) $(this).attr('href', app_href);
  });

$.ajaxPrefilter(function (options) {
  _fpa.app_paths.prefilter_ajax_options(options);
});

if (typeof Handlebars !== 'undefined') {
  Handlebars.registerHelper('app_path', function (path) {
    return _fpa.app_path(path);
  });
}

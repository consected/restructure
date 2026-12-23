_fpa.app_paths = (function () {
  var cached_config = null;
  var cached_patterns = [];
  var ajax_prefilter_registered = false;

  var app_paths = {
    _namespace_pattern: /^\/app_types\/[^/]+(?=\/|$)/,

    is_unscoped: function (path) {
      if (typeof path !== 'string') return false;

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
    },

    current_app_namespace: function () {
      var match = this._namespace_pattern.exec(window.location.pathname || '');
      return match ? match[0] : '';
    },

    app_path: function (path) {
      if (typeof path !== 'string' || path.length === 0) return path;
      if (path.charAt(0) === '#' || path.indexOf('//') === 0) return path;

      var current_namespace = this.current_app_namespace();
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
      if (this.is_unscoped(path_only) || this._namespace_pattern.test(path_only)) return path;

      if (absolute_url) {
        absolute_url.pathname = current_namespace + absolute_url.pathname;
        return absolute_url.toString();
      }

      return path_to_rewrite.charAt(0) === '/' ? current_namespace + path_to_rewrite : path;
    },

    app_relative_path: function (path) {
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

      var namespace = this.current_app_namespace();
      if (!namespace || path.indexOf(namespace) !== 0) return path;

      var next_character = path.charAt(namespace.length);
      if (next_character && next_character !== '/' && next_character !== '?' && next_character !== '#') return path;

      var relative_path = path.slice(namespace.length);
      if (!relative_path || relative_path.charAt(0) === '?' || relative_path.charAt(0) === '#') {
        return '/' + relative_path;
      }
      return relative_path;
    },

    normalize_rendered_paths: function (root) {
      var $root = $(root || document);
      var $links = $root.filter('a[href^="/"]').add($root.find('a[href^="/"]'));
      var $forms = $root.filter('form[action^="/"]').add($root.find('form[action^="/"]'));

      $links.each(function () {
        $(this).attr('href', app_paths.app_path($(this).attr('href')));
      });

      $forms.each(function () {
        $(this).attr('action', app_paths.app_path($(this).attr('action')));
      });
    },

    prefilter_ajax_options: function (options) {
      if (options && typeof options.url === 'string') {
        options.url = app_paths.app_path(options.url);
      }
    },

    setup: function () {
      $(document)
        .off('.fpaAppPaths')
        .on('click.fpaAppPaths mousedown.fpaAppPaths contextmenu.fpaAppPaths', 'a[href^="/"]', function () {
          var href = $(this).attr('href');
          var app_href = app_paths.app_path(href);
          if (app_href !== href) $(this).attr('href', app_href);
        });

      if (!ajax_prefilter_registered) {
        $.ajaxPrefilter(function (options) {
          app_paths.prefilter_ajax_options(options);
        });
        ajax_prefilter_registered = true;
      }
    }
  };

  return app_paths;
}());

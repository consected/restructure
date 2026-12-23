_fpa = {
  templates: {},
  partials: {},
  app: {},
  state: {
    caption_before: {},
    dialog_before: {},
    template_config: {},
    template_config_requests: {},
    template_config_v0_attempts: {},
  },

  preprocessors: {},
  loaded: {},

  before_send_processors: {},
  view_handlers: {},
  app_specific: {},
  version: '0',
  remote_request: null,
  remote_request_block: null,

  non_versioned_template_types: [
    'trackers',
    'player_infos',
    'pro_infos',
    'addresses',
    'player_contacts',
    'nfs_store/manage/stored_files',
    'nfs_store/manage/archived_files',
    'nfs_store_containers',
    'messages',
    'masters',
    'masterss',
    'search_actions',
    'user_profiles',
    'user_preferences'
  ],

  page_transition_callback: null,

  result_target: function (block) {
    var d = $(block).attr('data-result-target');
    if (d && d.length > 1) return d;
    return null;
  },
  ajax_working: function (block) {
    try {
      var $block = $(block);

      var do_action = function ($block) {
        $block.addClass('ajax-running').removeClass('ajax-canceled');
        var bclicked = $block.data('button_clicked');
        if (bclicked) bclicked.addClass('ajax-clicked-running');
        var d = _fpa.result_target(block);
        if (d) $(d).addClass('ajax-running');
      };

      do_action($block);
      // data-working-target attribute allows us to indicate
      // a specific element is the target and is loading,
      // rather than the link or button we clicked.
      var alt_target = $block.attr('data-working-target');
      if (alt_target) do_action($(alt_target));
    } catch (err) { }
  },
  update_state_now: function () {
    _fpa.state.now = _fpa.utils.DateTime.now().toUTC().toISO();
  },
  setup_ajax_state_updates: function () {
    $(document).off('ajaxComplete.fpaNow').on('ajaxComplete.fpaNow', function () {
      _fpa.update_state_now();
    });
  },
  ajax_done: function (block) {
    try {
      var $block = $(block);

      var do_action = function ($block) {
        $block.removeClass('ajax-running').removeClass('ajax-canceled');
        var bclicked = $block.data('button_clicked');
        if (bclicked) bclicked.removeClass('ajax-clicked-running').blur();
        $block.data('button_clicked', null);
        var d = _fpa.result_target(block);
        if (d) $(d).removeClass('ajax-running').removeClass('ajax-canceled');
      };

      do_action($block);
      // data-working-target attribute allows us to indicate
      // a specific element is the target and is loading,
      // rather than the link or button we clicked.
      var alt_target = $block.attr('data-working-target');
      if (alt_target) do_action($(alt_target));
    } catch (err) { }
    _fpa.remote_request = null;
    _fpa.state.search_running = false;
  },
  ajax_canceled: function (block) {
    try {
      var $block = $(block);
      $block.removeClass('ajax-running').addClass('ajax-canceled');
      var bclicked = $block.data('button_clicked');
      if (bclicked) bclicked.removeClass('ajax-clicked-running').blur();
      $block.data('button_clicked', null);
      var d = _fpa.result_target(block);
      if (d) $(d).removeClass('ajax-running').addClass('ajax-canceled');
    } catch (err) { }
    _fpa.remote_request = null;
    _fpa.state.search_running = false;
  },
  compile_templates: function () {
    $('body').addClass('status-compiling');

    // Alias Handlebars registries to _fpa for compatibility
    // Precompiled templates auto-register to Handlebars.templates and Handlebars.partials
    _fpa.templates = Handlebars.templates = Handlebars.templates || {};
    _fpa.partials = Handlebars.partials = Handlebars.partials || {};

    // Note: status-compiled is set by one_time_setup after all templates are loaded
  },

  send_ajax_request: function (url, options) {
    if (!options) options = {};

    options.url = url;
    $.rails.ajax(options).done(function (data, status, xhr) {
      var el = $('.temp-ajax-requester');
      if (el.length === 0) {
        el = $('a.temp-ajax-requester');

        if (el.length === 0) {
          el = $('<a data-remote="true" class="hidden temp-ajax-requester">background</a>');
          $('body').append(el);
        }
      }

      var tac = options.try_app_callback;
      if (tac) el[0].app_callback = tac;

      tac = options.try_app_post_callback;
      if (tac) el[0].app_post_callback = tac;

      $.rails.fire(el, 'ajax:success', [data, status, xhr]);
    });
  },

  // View a handlebars template
  // unless the block or its parent are marked as having been processed already
  // block - jQuery element to update
  // template_name
  // data - data context for handlebars
  // options  - currently options.position  =  null, 'before' or 'after'
  // before or after will place the result before or after the block (and empty the block)
  // alt_preprocessor - alternative preprocessor function to use if the template name doesn't work
  // The exception to the positioning of 'before' and 'after' is that if
  // the rendered template html has an id for its root element
  // that already exists on the page, the result will replace that existing element.
  // This maintains the integrity of ids in the DOM, and prevents the need to handle specific
  // replace functionality within preprocessors
  // The function returns a promise, resolved when then template has been fully prepared and rendered
  view_template: function (block, template_name, data, options, alt_preprocessor) {
    return new Promise(function (resolve, reject) {
      // Prevent an attempt to render the template in a block that has already been rendered in this request
      if (block.hasClass('view-template-created') || block.parent().hasClass('view-template-created')) {
        console.debug(`block already rendered`)
        resolve();
        return
      };

      // Potentially don't reload, especially if a sidebar request has been made
      // Allow this to be overridden in specific cases by specifying data-ignore-no-load="true"
      // which can allow this to operate with activity logs embedded in portal pages 
      if (block.parents('[data-no-load]').length &&
        !block.parents('[data-ignore-no-load]').length &&
        !block.attr('data-ignore-no-load')
      ) {
        console.debug(`prevented reload for no-load`)
        resolve();
        return
      };

      _fpa.ajax_working(block);
      if (!options) options = {};
      if (!options.position) {
        block.html('');
      }

      if (data.multiple_results) {
        data.results_count = data[data.multiple_results].length
        block.attr('data-multiple-results-count', data.results_count)
      }

      _fpa.prepare_template(block, template_name, data, options);
      _fpa.do_preprocessors(template_name, block, data, alt_preprocessor);
      _fpa.prepare_template_configs(data).then(function () {
        _fpa.render_template(block, template_name, data, options, alt_preprocessor);
        resolve();
      });
    });
  },

  prepare_template: function (block, template_name, data, options) {
    if (!template_name) {
      console.error('no template_name provided');
      return;
    }

    if (template_name.indexOf('-OPTION_TYPE-') > 0) {

      var option_type, default_option_type_name;
      for (var k in data) {
        var data_item = data[k];
        if (data.hasOwnProperty(k) && data_item) {
          default_option_type_name = data_item.default_option_type_name
          option_type = data_item.option_type;
          break;
        }
      }
      if (!option_type) {
        option_type = (default_option_type_name || 'default').hyphenate();
      }
      else {
        option_type = option_type.hyphenate();
      }
      template_name = template_name.replace('-OPTION_TYPE-', `-${option_type}-`);
    }

    // Pull the template from the pre-compiled templates
    var template = _fpa.templates[template_name];
    if (!template) {
      console.log('Template not found: ' + template_name);
    }

    // Pass the template back in the options for use later
    options.template = template;
    options.template_name = template_name;
  },

  // Short key for the signed-in session and access context, added to template_config URLs so a
  // browser-cached response is never reused after a new sign in, user, app type or role change.
  template_config_session_key: function () {
    var user = _fpa.state.current_user, admin = _fpa.state.current_admin;
    var parts = [
      user ? [user.id, user.current_sign_in_at, user.app_type_id, (_fpa.state.current_user_roles || []).slice().sort()] : null,
      admin ? [admin.id, admin.current_sign_in_at] : null
    ];
    var text = JSON.stringify(parts), hash = 5381;
    for (var i = 0; i < text.length; i++) hash = ((hash * 33) ^ text.charCodeAt(i)) >>> 0;

    var session_hash = hash.toString(36), salt = _fpa.state.template_config_salt;
    return typeof salt === 'string' && /^[0-9a-z]+$/.test(salt) ? salt + '.' + session_hash : session_hash;
  },

  // Points the v0 alias of a state container (template_config slot, labels, caption_before or show_if
  // forms) at value, which is the slot for a live state with the given live_order. The slot token is
  // only an identity (a hash when config libraries are used), so states are compared by live_order,
  // which strictly increases with every change of the live definition. A newer v0 is never
  // replaced: a form served for an older state, e.g. by a worker with stale definitions, must not
  // win. Containers whose v0 carries no live_order (labels, caption_before, show_if forms) always
  // accept the promotion. Returns whether v0 was assigned.
  promote_template_state_v0: function (target, value, live_order) {
    var installed = target.v0 && target.v0.live_order;
    if (typeof installed === 'number' && typeof live_order === 'number' && installed > live_order) return false;

    target.v0 = value;
    return true;
  },

  // The versioned definition items (dynamic model, activity log, external identifier) embedded in a
  // data item through embedded_item and embedded_items, as [{ item, type, version }].
  template_config_dependencies: function (data_item) {
    var embedded_items = [];
    if (data_item.embedded_item) embedded_items.push(data_item.embedded_item);
    if (Array.isArray(data_item.embedded_items)) embedded_items = embedded_items.concat(data_item.embedded_items);

    return embedded_items.map(function (item) {
      var type = item.item_type || item.resource_name || item.name_with_option_type || item.model_data_type;
      var is_versioned = ['dynamic_model', 'activity_log', 'external_identifier']
        .indexOf(String(item.model_data_type)) >= 0 ||
        /^(dynamic_model|activity_log|external_identifier)__/.test(String(type || ''));

      return is_versioned ? { item: item, type: type, version: item.vdef_version || 'v0' } : null;
    }).filter(Boolean);
  },

  // The identity of the embedded dependencies, used so that requests sharing a root record and
  // version are still separate when their embedded items are at different versions.
  template_config_dependency_groups: function (dependencies) {
    return dependencies.map(function (dependency) {
      return JSON.stringify([
        dependency.type,
        dependency.item.name_with_option_type || dependency.item.option_type || dependency.type,
        dependency.version
      ]);
    }).sort();
  },

  // A slot installed by a form for a live record can sit beside an older v0 alias, because
  // forms only promote v0 from their own option type. The v0 alias is stale when the live slot for
  // the requested version has a newer live_order; historical versions never use v0.
  template_config_v0_alias_is_stale: function (data_item, template_config, version) {
    if (data_item.def_version || version === 'v0') return false;

    var v0_order = template_config.v0 && template_config.v0.live_order;
    var slot_order = template_config[version] && template_config[version].live_order;
    return typeof v0_order === 'number' && typeof slot_order === 'number' && v0_order < slot_order;
  },

  // The name of the state slot container for the option type of a record, which is the only one
  // that holds the config the record renders with. Null when the record does not identify its
  // option type, in which case any container for the item type may supply the slot.
  template_config_option_slot_name: function (data_item) {
    if (!data_item.item_type || !data_item.option_type) return null;

    return (String(data_item.item_type) + '_' + String(data_item.option_type)).underscore();
  },

  // Reports whether the state slot for one item and version is present, and whether it sits
  // beside a stale v0 alias. A record that identifies its option type needs the slot of that
  // option type: a slot present only under the base type name (installed by a form of another option
  // type) is not enough, and is reported as option_slot_missing.
  template_config_slot_status: function (data_item, data_type, version) {
    var status = { present: false, v0_stale: false };
    var option_slot_name = _fpa.template_config_option_slot_name(data_item);
    var other_container_has_slot = false;
    var type_names = [
      data_item.item_type,
      data_item.model_data_type,
      data_item.resource_name,
      data_item.name_with_option_type,
      data_type
    ];
    for (var type_index = 0; type_index < type_names.length; type_index++) {
      if (!type_names[type_index]) continue;

      var type_name = String(type_names[type_index]);
      var type_parts = type_name.split('__');
      var last_type_part = type_parts.pop();
      var singular_type_name = type_parts.concat(last_type_part.singularize()).join('__');
      var candidate_type_names = [type_name, singular_type_name];

      for (var candidate_index = 0; candidate_index < candidate_type_names.length; candidate_index++) {
        var template_config = _fpa.state.template_config[candidate_type_names[candidate_index]];
        if (!template_config) continue;

        if (Object.prototype.hasOwnProperty.call(template_config, version)) {
          if (option_slot_name) {
            other_container_has_slot = true;
            continue;
          }

          status.present = true;
          if (_fpa.template_config_v0_alias_is_stale(data_item, template_config, version)) status.v0_stale = true;
        }
      }
    }

    if (option_slot_name) {
      var option_config = _fpa.state.template_config[option_slot_name];
      if (option_config && Object.prototype.hasOwnProperty.call(option_config, version)) {
        status.present = true;
        status.v0_stale = _fpa.template_config_v0_alias_is_stale(data_item, option_config, version);
      } else if (other_container_has_slot) {
        status.option_slot_missing = true;
      }
    }

    return status;
  },

  // Reports whether every required slot (the root and its versioned embedded items) is present,
  // and whether any of them sits beside a stale v0 alias. option_slot_missing is set when the slot
  // that is missing is present under another option type of the same item type.
  template_config_slots_status: function (data_item, data_type, version, dependencies) {
    var root_status = _fpa.template_config_slot_status(data_item, data_type, version);
    var status = { present: root_status.present, v0_stale: root_status.v0_stale };
    if (root_status.option_slot_missing) status.option_slot_missing = true;
    if (!status.present) return status;

    for (var dependency_index = 0; dependency_index < dependencies.length; dependency_index++) {
      var dependency = dependencies[dependency_index];
      var dependency_status = _fpa.template_config_slot_status(dependency.item, dependency.type, dependency.version);
      if (!dependency_status.present) {
        status.present = false;
        if (dependency_status.option_slot_missing) status.option_slot_missing = true;
        return status;
      }
      if (dependency_status.v0_stale) status.v0_stale = true;
    }

    return status;
  },

  // A function that provides a promise.
  // Allow background loading of versioned definition template configs
  // that have not already been downloaded.
  // The promise is only resolved when the download has completed.
  prepare_template_configs: function (data) {
    return new Promise(function (resolve, reject) {
      var data_type = data.multiple_results;

      if (!data_type) {
        var data_for_data_type;
        for (var k in data) {
          if (k == 'masters' || k.indexOf('_') != 0) {
            data_type = k;
            break;
          }
        }

        data_for_data_type = data[data_type];

        // Model references have an item type attribute.
        // Do NOT default vdef_version to a placeholder value here. Defaulting to a
        // literal like 'v' would diverge from the multi-results path (which leaves
        // it undefined when the record is unversioned) and produce a different
        // template_config_versions cache key for the same record, causing
        // duplicate template-config requests for unversioned records.
        if (data_for_data_type) {
          var item_type = data_for_data_type.item_type || data_type;
        } else {
          var item_type = data_type;
        }

        var data_array = [data_for_data_type];
        var url_data_type = item_type.split('__').join('/');
        // A key that is already plural (such as masters) is not pluralized again
        if (item_type != data_type || !/s$/.test(item_type)) url_data_type = url_data_type.pluralize();
      } else {
        var data_array = data[data_type];
        var url_data_type = data_type.split('__').join('/');
      }

      var list_data_items = [];
      var list_data_item_state_ids = [];
      var v0_attempt_keys = [];
      var request_group_ids = Object.create(null);
      var pending_requests = [];

      if (!url_data_type || _fpa.non_versioned_template_types.indexOf(url_data_type) >= 0) {
        console.debug(`nothing: ${!url_data_type} or no non versioned template types`)
        resolve();
        return;
      }

      var data_master_id;

      for (var k in data_array) {
        if (!data_array.hasOwnProperty(k)) continue;

        var data_item = data_array[k];
        data_master_id = data_master_id || data && data.master_id || data_item && data_item.master_id;
        if (data_item) {
          var did = url_data_type + '/' + data_item.id;
          if (data_item.vdef_version) did += '/' + data_item.vdef_version;
          var requested_version = data_item.vdef_version || 'v0';
          var option_type = data_item.name_with_option_type || data_item.option_type ||
            data_item.item_type || data_item.resource_name || data_type;
          if (!data_item.id) continue;

          var dependencies = _fpa.template_config_dependencies(data_item);
          var dependency_groups = _fpa.template_config_dependency_groups(dependencies);
          var request_group_id = JSON.stringify([url_data_type, option_type, requested_version, dependency_groups]);
          // Requests that share a root record and version still differ when their embedded
          // items are at different versions, so the dependency identity is part of the key.
          var pending_key = dependency_groups.length ? did + '|' + JSON.stringify(dependency_groups) : did;

          var pending_request = _fpa.state.template_config_requests[pending_key];
          if (pending_request) {
            pending_requests.push(pending_request);
            continue;
          }

          var slots_status = _fpa.template_config_slots_status(data_item, data_type, requested_version, dependencies);
          if (slots_status.present) {
            // Fetch once to reconcile a stale v0 alias; a worker that still answers with an older
            // token must not cause a refetch on every render.
            if (!slots_status.v0_stale || _fpa.state.template_config_v0_attempts[pending_key]) continue;

            _fpa.state.template_config_v0_attempts[pending_key] = true;
            v0_attempt_keys.push(pending_key);
          } else if (slots_status.option_slot_missing) {
            // The slot is present only for another option type of the item type, so the record's own
            // option type slot is fetched, once, in case the response can't supply it.
            var option_attempt_key = pending_key + '|option-slot';
            if (_fpa.state.template_config_v0_attempts[option_attempt_key]) continue;

            _fpa.state.template_config_v0_attempts[option_attempt_key] = true;
            v0_attempt_keys.push(option_attempt_key);
          }

          if (list_data_item_state_ids.indexOf(pending_key) < 0) list_data_item_state_ids.push(pending_key);
          if (!Object.prototype.hasOwnProperty.call(request_group_ids, request_group_id)) {
            request_group_ids[request_group_id] = data_item.id;
            list_data_items.push(data_item.id);
          }
        }
      }
      if (list_data_items.length == 0 || !list_data_items[0]) {
        console.log('no template configs to get');
        Promise.all(pending_requests).then(resolve);
        return;
      }

      var url = '';
      if (data_master_id) {
        url = '/masters/' + data_master_id;
      }

      var request_cache_version = encodeURIComponent(JSON.stringify(Object.keys(request_group_ids).sort()));
      url = url + '/' + url_data_type + '/' + list_data_items.join(',') + '/template_config?v=' + request_cache_version +
        '&s=' + _fpa.template_config_session_key();

      var resolve_request;
      var request_promise = new Promise(function (request_resolve) {
        resolve_request = request_resolve;
      });
      list_data_item_state_ids.forEach(function (did) {
        _fpa.state.template_config_requests[did] = request_promise;
      });

      $.ajax(url, {
        success: function (data) {
          // Iterate all the returned scripts and only add them to the DOM if a script with the same id
          // doesn't already exist. This prevents accidental bloating of the DOM with duplicates.
          // Append to <head> so that injected config scripts (which set up _fpa.state.template_config
          // version keys) are always inserted into a live DOM node and evaluated by the browser.
          // (The previous insertion point #master-main-template no longer exists in the DOM after
          // the Handlebars precompilation refactoring, so temploc.after() was silently a no-op.)
          $(data).each(function () {
            var templateid = $(this).attr('id');
            console.debug(`got template ${templateid}`)
            if (!$('#' + templateid).length) {
              $('head').append($(this));
            }
          });
          _fpa.compile_templates();
          list_data_item_state_ids.forEach(function (did) {
            delete _fpa.state.template_config_requests[did];
          });
          resolve_request();
        },
        error: function (data) {
          // list_data_item_state_ids is an Array of cache keys. Iterate values
          // (not numeric indices) so that we actually clear the failed cache
          // entries and a subsequent call can retry the fetch. Previously this
          // used `for ... in`, which iterates indices on arrays and so wrote
          // junk numeric keys while leaving the real cache entries marked true,
          // permanently blocking retries after a transient failure.
          list_data_item_state_ids.forEach(function (did) {
            console.error(`Failed to get template ${did}`);
            delete _fpa.state.template_config_requests[did];
          });
          v0_attempt_keys.forEach(function (key) {
            delete _fpa.state.template_config_v0_attempts[key];
          });
          resolve_request();
        },
      });

      pending_requests.push(request_promise);
      Promise.all(pending_requests).then(resolve);
    });
  },

  // Render a retrieved template using the appropriate data in the DOM
  render_template: function (block, template_name, data, options, alt_preprocessor) {
    var template = options.template;
    template_name = options.template_name || template_name;

    if (!template) {
      console.log(`template not set for render_template with name ${template_name}`);
      // Attempt to prepare the template again
      _fpa.prepare_template(block, template_name, data, options);
      template = options.template;
      template_name = options.template_name || template_name;
    } else {
      console.debug(`rendering template ${template_name}`)
    }

    var process_block = block;

    // Throw away the result if told to show no result
    if (!options.show_no_result) {

      if (template) {
        // Render the result using the template and data
        try {
          var html = template(data);
        } catch (err) {
          console.error(`${err} template function not defined for ${template_name}`);
          console.error(err.stack);
        }
        html = $(html).addClass('view-template-created');
      }

      if (!html || html.length === 0) {
        console.log(`no html returned from template ${template_name}`);
      }

      var new_block = block;

      // Position the result before, after or in the current block
      if (options.position && options.position.indexOf('before') === 0) {
        var beforeBlock = block;
        if (options.position.indexOf('parent') > 0) {
          beforeBlock = block.parent();
        }

        new_block = html;
        var id = new_block ? new_block.attr('id') : undefined;
        // If the results has a root element with an id that exist in the DOM already,
        // TODO: !!!! this seems wrong - we don't want duplicate items !!!! and has not been created in this transaction,
        // replace it rather than placing the result before the specified block

        var existing = $('#' + id); //.not('.view-template-created');
        if (existing.length > 0) {
          existing.replaceWith(new_block);
        } else {
          beforeBlock.before(new_block);
        }
        process_block = new_block;
        block.html('');
      } else if (options.position && options.position.indexOf('after') === 0) {
        var afterBlock = block;
        if (options.position.indexOf('parent') > 0) {
          afterBlock = block.parent();
        }

        new_block = html;
        var id = new_block ? new_block.attr('id') : undefined;
        var existing = $('#' + id);
        // If the results has a root element with an id that exist in the DOM already,
        // replace it rather than placing the result after the specified block
        if (existing.length > 0) {
          existing.replaceWith(new_block);
        } else {
          afterBlock.after(new_block);
        }
        block.html('');
        process_block = new_block;
      } else {
        new_block = html;

        // If the results has a root element with an id that matches the existing block,
        // replace it rather than placing the result inside the current item
        if (new_block && block.attr('id') && block.attr('id') == new_block.attr('id')) {
          block.replaceWith(new_block);
        } else {
          // Just replace the content of the specified block
          block.html(html);
        }
      }
    }
    // We handle the post processing in a timeout to give the UI the opportunity to render the
    // template, providing for a more responsive, less jerky experience.
    window.setTimeout(function () {
      _fpa.do_postprocessors(template_name, process_block, data, alt_preprocessor);
      _fpa.reset_page_size();
      _fpa.ajax_done(block);
    }, 1);
  },

  // For certain layouts with clever fixed positioning requirements, allow the
  // page dimensions to be set after major changes to the page
  reset_page_size: function () { },

  // Provide inheritance style functionality of javascript prototypes
  inherit_from: function (original_prototype, new_t) {
    function F() { }
    F.prototype = original_prototype;
    $.extend(F.prototype, new_t);
    return F.prototype;
  },

  // Sometimes we need a preprocessor or postprocessor to be able to define a callback that will be called on the next successful
  // AJAX response. This function attempts to call that callback if it has been set, and then clears it after use.
  try_app_callback: function (el, xhr) {
    var data = xhr.responseJSON || $(xhr.responseText);

    if (el[0].app_callback) {
      el[0].app_callback(el[0], data);
      el[0].app_callback = null;
    }
  },

  try_app_post_callback: function (el) {
    if (el[0].app_post_callback) {
      el[0].app_post_callback(el[0]);
      el[0].app_post_callback = null;
    }
  },

  // Preprocess data before it is sent (submitted forms, for example)
  // Add the data-before-send-processor="<function name>" to the form block
  // Ensure there is a matching function in _fpa.before_send_processors object.
  do_before_send: function (block, alt_proc) {
    const proc = block.attr('data-before-send-processor');
    if (!proc) return;

    const fn = _fpa.before_send_processors[proc];
    if (fn) fn(block);
  },

  // Run preprocessing function
  // Use the *pre* argument as the primary function name to use
  // If not found using this, and alt_preprocessor is specified, try this instead
  // Finally, run the default preprocessor, indicating if either pre or alt_
  // preprocessors were run, allowing the default preprocessor
  // logic to selectively run some or all of the functionality.
  do_preprocessors: function (pre, block, data, alt_preprocessor) {
    var procfound = false;
    if (pre) {
      pre = pre.replace(/-/g, '_');
      if (_fpa.preprocessors[pre]) {
        console.debug(`preprocessor ${pre}()`)
        _fpa.preprocessors[pre](block, data);
        procfound = true;
      }
    }

    // Don't use the alt processor if we managed to process the
    // primary one. We can force the use of it in certain situations
    // if needed by adding data-add-preprocessor="true" to the block
    const add_pp = block.attr('data-add-preprocessor');

    if ((!procfound || add_pp) && alt_preprocessor) {
      alt_preprocessor = alt_preprocessor.replace(/-/g, '_');
      if (_fpa.preprocessors[alt_preprocessor]) {
        _fpa.preprocessors[alt_preprocessor](block, data);
        procfound = true;
      }
    }

    if (_fpa.app_specific.preprocessor) {
      _fpa.app_specific.preprocessor(block, data);
    }

    _fpa.preprocessors.default(block, data, procfound);
  },

  do_postprocessors: function (pre, block, data, alt_processor) {
    var procfound = false;
    if (pre) {
      pre = pre.replace(/-/g, '_');
      if (_fpa.postprocessors[pre]) {
        _fpa.postprocessors[pre](block, data);
        procfound = true;
      }
    }

    // Don't use the alt processor if we managed to process the
    // primary one. We can force the use of it in certain situations
    // if needed by adding data-add-postprocessor="true" to the block
    const add_pp = block.attr('data-add-postprocessor');

    if ((!procfound || add_pp) && alt_processor) {
      alt_processor = alt_processor.replace(/-/g, '_');
      if (_fpa.postprocessors[alt_processor]) {
        _fpa.postprocessors[alt_processor](block, data);
        procfound = true;
      }
    }

    if (_fpa.app_specific.postprocessor) {
      _fpa.app_specific.postprocessor(block, data);
    }

    _fpa.postprocessors.default(block, data, procfound);
  },

  // Handle AJAX calls made through Rails data-remote="true" functionality
  handle_remotes: function () {
    if (_fpa.state.remotes_setup) return;
    console.log('Handling remotes');
    var sel = "form[data-remote='true'], a, btn";

    $(document)
      .on('click', sel, function (ev) {
        // Clear flash notices by clicking an ajax enabled link or form
        if ($(this).attr('disabled')) return;
        if ($(this).is(':visible') && !$(this).hasClass('keep-notices')) {
          _fpa.clear_flash_notices();
        }
      })
      .on('ajax:before', sel, function (ev) {
        // Prevent this being handled in a parent, such as happens if we have a link in a form
        if (ev.target != ev.currentTarget) {
          console.log('target doesn\'t match')
          return;
        }

        var block = $(this);
        _fpa.remote_request = null;
        _fpa.remote_request_block = block;

        var bclicked = block.find('input[type="submit"], button');

        if (bclicked.is(':focus')) {
          block.data('button_clicked', bclicked);
        } else {
          block.data('button_clicked', null);
        }

        // If a form was submitted, clear any of the enclosed .field-was-changed flags
        // If not a form submit or cancel and there is an outer form that holds fields with this flag
        // show the user a notice and allow them to cancel or continue the save.
        var bsubmitted = block.find('input[type="submit"]:focus');
        if (bsubmitted.length) {
          block.find('.field-was-changed').removeClass('field-was-changed');
          block.parents('form').find('.field-was-changed').removeClass('field-was-changed');
          var cfs = block.parents('[data-model-data-type="activity_log"]').find('.field-was-changed').not('.ignore-field-change');
          if (block.parents('.prevent-reload-on-reference-save').length === 0 && cfs.length) {
            cfs.addClass('changed-field-danger');
            _fpa.flash_notice('Form fields have not been saved. Do you want to <a class="btn btn-default submit-cancel-change">cancel and keep editing</a> so you can save your changes, or <a class="btn btn-danger submit-continue-change">delete your changes and continue</a>', 'warning');

            $('.alert a.submit-continue-change').on('click', function () {
              block.parents('[data-model-data-type="activity_log"]').find('.field-was-changed').removeClass('field-was-changed');
              bsubmitted.click();
              _fpa.clear_flash_notices();
              cfs.removeClass('changed-field-danger');
            })
            $('.alert a.submit-cancel-change').on('click', function () {
              _fpa.clear_flash_notices();
              cfs.removeClass('changed-field-danger');
            })
            ev.preventDefault();
            console.debug('prevented cancelled request')
            return false;
          }
        }

        // Handle the special case where we don't want the request to continue if the
        // triggering element has the class prevent-on-collapse and it is collapsed.
        // This allows for expanders to only trigger in one direction,
        // when expanding rather than collapsing
        if ($(this).hasClass('prevent-on-collapse') && !$(this).hasClass('collapsed')) {
          ev.preventDefault();
          console.debug('prevented collapsed request')
          return false;
        }

        // Add the class prevent-first-ajax to a data-remote link
        // to prevent the first ajax call from this link, then re-enable future requests
        if ($(this).hasClass('prevent-first-ajax')) {
          ev.preventDefault();
          $(this).removeClass('prevent-first-ajax');
          console.debug('prevented first ajax')
          return false;
        }

        if ($(this).hasClass('one-time-only-ajax')) {
          if ($(this).hasClass('one-time-only-fired')) {
            ev.preventDefault();
            console.debug('prevented one time only')
            return false;
          } else {
            $(this).addClass('one-time-only-fired');
          }
        }

        _fpa.preprocessors.before_all(block);
        _fpa.do_before_send(block);

        _fpa.ajax_working(block);
        _fpa.form_utils.set_field_errors(block);

        // data-only-for allows hidden and other inputs to be blanked if the dependent
        // 'only-for' input is blank. This ensures the data is set only for the times when the
        // related data is a real value
        $(this)
          .find('[data-only-for]')
          .each(function () {
            var dof = $(this).attr('data-only-for');
            var all_null = true;
            $(dof).each(function () {
              var dofv = $(this).val();
              if (dofv !== null && dofv !== '') all_null = false;
            });

            if (all_null) {
              $(this).removeClass('has-value').val('');
            }
          });

        return true;
      })
      .on('ajax:beforeSend', sel, function (ev, xhr) {
        // Save the current AJAX request so that we have the opportunity to cancel it before it completes
        _fpa.remote_request = xhr;
      })
      .on('ajax:success', sel, function (e, data, status, xhr) {
        // Since the result was a success, reset the client-side session timeout counter
        // This is required, otherwise a user working on a single page application for an extended
        // period of time could get bounced out of the page because the client thinks they have timed out,
        // but their session is still valid and active after multiple AJAX requests
        _fpa.status.session.reset_timeout();
        var block = $(this);
        var data = xhr.responseJSON;
        if ($(this).is(':visible') && !$(this).hasClass('keep-notices')) {
          _fpa.clear_flash_notices();
        }
        _fpa.ajax_done(block);

        var prep_template_promises = [];

        // Attempt an app-specific callback that a preprocessor may have created.
        // Typically used by special UI blocks that need to perform additional functions before the response
        // attempts to process
        _fpa.try_app_callback($(this), xhr);

        // If the result is JSON process the data
        // else, process the rendered HTML
        if (data) {
          var t;
          var t_force;
          var use_target = false;

          if (data.flash_message_only) {
            _fpa.flash_notice(data.flash_message_only);
            return;
          }

          // Identify whether to target the results at a single dom element or to handle data subscriptions
          // Check the first entry in the returned data to see if the record indicates it was created
          // This will not show if a result set of multiple items is returned
          // (whether the result of an index or a create that affected multiple items)
          // which is the desired effect, as multiple results must not be directed at a single DOM element
          // Results that were not newly created can be directed at the specified data-result-target if other data-sub-item
          // markup is not found for returned item.
          t = $(this).attr('data-result-target');
          var item_key;
          var dataitem;
          var target_data;

          // Handle the requirement that data in the response may not have an exact matching key to the template.
          // For example, activity log blank items have this, where the template name is "activity_log__player_contact_phone_blank_log"
          // but the data comes back from a standard ActivityLog::PlayerContactPhone object and therefore has a JSON response
          // keyed by "activity_log__player_contact_phone"
          // The block markup (the form) can use data-use-alt-result-key="activity_log__player_contact_phone_blank_log" to force
          // the use data into the key the template is expecting
          var alt_data_key = block.attr('data-use-alt-result-key');

          if (data.multiple_results && data.original_item) {
            item_key = data.multiple_results;
            dataitem = data.original_item;
            target_data = {};

            target_data[dataitem.item_type] = dataitem;
          } else {
            // Get the first data key (ignoring _control, which is used for non-data management tasks)
            for (item_key in data) {
              if (data.hasOwnProperty(item_key) && item_key != '_control') break;
            }

            if (alt_data_key && alt_data_key != item_key) {
              data[alt_data_key] = data[item_key];
              dataitem = data[alt_data_key];
              // delete the original key, so we don't use it mistakenly elsewhere
              delete data[item_key];
            } else {
              dataitem = data[item_key];
            }
            target_data = data;
            // Ensure we use the target if there are multiple results specified, but no original item from a create or merge
            t_force = !!data.multiple_results;
          }

          var t_abs_force = false;
          if ($(this).attr('data-result-target-force') === 'true') t_abs_force = true;

          // If a triggering block has the attribute data-result-target
          // decide if the rendered template should display where this attribute requests
          // We use the specified result-target if we get a _created or _merged response (when the request
          // is returning a result that is mostly likely different to that we would normally expect, such as an update returning a list of changed elements).
          // If no data-sub-item or data-sub-list is specified that matches a key in the response data, then we really have no other option but to position the result
          // where requested.
          // Finally if the results are 'multiple_results' but there was no original_item specified, then this a pure index. If there is a target, use it.
          if (
            t &&
            (t_abs_force ||
              t_force ||
              dataitem === null ||
              dataitem['_created'] ||
              dataitem['_merged'] ||
              $('[data-sub-item="' + item_key + '"], [data-sub-list="' + item_key + '"] [data-sub-item]').length ===
              0 ||
              $(this).parents('[data-result-target-for-child]').length > 0)
          ) {
            use_target = true;
          }
          console.debug(`use target (${use_target}) for ${t}`)

          var options = {};
          if (use_target) {
            // Check if a parent tells us to use a different target (a div around a form can force this to point to a specific location by putting the
            // target in the data-result-target-for-child attribute)
            var base_block = $('body');
            // Should we prevent a parent from redirecting the result?,
            // which can happen even with `data-result-target-force=true`
            var abs_loc = $(this).attr('data-result-abs-loc') == 'true';
            if (abs_loc) {
              // Ensure other handlers for the same event don't fire. jQuery only
              // stops others.
              e.stopImmediatePropagation();
            }
            else {
              var pt = $(this).parents('[data-result-target-for-child]').first();
              if (pt.length == 1) {
                drtc = pt.attr('data-result-target-for-child');
                if (drtc) {
                  t = drtc;
                  base_block = $(this).parents('[data-template]');
                }
              }
            }
            // A specific target was specified and is being used.
            // Handle class markup that state whether to target this item directly, or add new elements above or below
            // the targeted element
            var b = base_block.find(t);
            if (b.hasClass('new-block')) {
              if (b.hasClass('new-after-parent')) options.position = 'after parent';
              else if (b.hasClass('new-before-parent')) options.position = 'before parent';
              else if (b.hasClass('new-below')) options.position = 'after';
              else if (b.hasClass('new-after')) options.position = 'after';
              else options.position = 'before';
            }

            // Do not add the result template if the class show-no-result is set on the target container.
            // Pre and post processors are still called though.
            if (b.hasClass('show-no-result')) {
              options.show_no_result = true;
            }
            // Since we may have specified multiple items to match the target, run through each in turn
            // making sure to use any specific templates they specify
            var default_tname = $(this).attr('data-template');
            console.debug(`template name: ${default_tname} - ${b.length}`)
            b.each(function () {
              var $this = $(this);

              // Render the template result using the data-template attribute name for the template
              // It is possible that this request will be canceled within view_template, avoiding double-rendering of items.
              // That said, if the view_template request completes fully, no subsequent processing will overwrite this block's contents
              // (which can happen with complex interactions otherwise)
              var tname = default_tname;
              var alt_tname = $this.attr('form-res-template');
              if (alt_tname && alt_tname !== '') {
                tname = alt_tname;
              }

              if (!tname) {
                console.log('Warning: data-template for this triggering element was not found');
                console.log($this);
              }

              var pre = $(this).attr('data-preprocessor');
              var prom = _fpa.view_template($this, tname, target_data, options, pre);
              console.debug(`Added a promise ${prom}`)
              prep_template_promises.push(prom);
              prom.then(function () {
                _fpa.try_app_post_callback($this);
              });
            });
          }

          console.debug(`prep template promises: ${prep_template_promises}`)
          // Wait on all previous templates being viewed, to ensure items aren't overwritten incorrectly
          Promise.all(prep_template_promises)
            .then(function () {
              console.debug(`all promises resolved for ${block}`)
              _fpa.display_result(block, data, t_abs_force, alt_data_key)
            })
            .catch((error) => {
              console.error(error.message);
            });

        } else {
          var put_in_position = function (t, d) {
            var pos = t.attr('data-result-position');
            if (pos == 'replace') t.replaceWith(d);
            else if (pos == 'before') t.before(d);
            else if (pos == 'after') t.after(d);
            else {
              t.html(d);
              t.removeClass('hidden');
              t.show();
            }
          };

          // Since the results was basic HTML rendered by a partial typically, just push it into the
          // DOM where specified
          var html = $(xhr.responseText);
          $('.query-error').remove();
          var updated = 0;

          // Set up an array that can be used in preprocessor to assign data in postprocessors, etc.
          if (!data) data = {};

          var trigger = $(this);
          var h_res = html.find('[data-result]')
          console.debug(`html result count: ${h_res.length}`)
          h_res.each(function () {
            var d = $(this);
            var di = d.attr('data-result');
            // Special case: handle the replacement of the element id specified
            // on this data-result item. Use # to specify the selector fully (other selectors may be used)
            var rid = d.attr('data-replace-element-id');
            var isform = d.find('form');
            var formcontainer = $(e.currentTarget).parents('[data-form-container]');

            if (trigger.attr('data-target-force') === 'true') {
              var t = trigger.attr('data-target');
              if (!t || t === '')
                console.error(
                  'Failed due to no data-target attribute being set when data-target-force is true and the result is an HTML block'
                );
              var targets = $(t);
              e.stopPropagation();
            } else if (rid) {
              // Replace element with id matching [data-replace-id] attribute `rid`
              var targets = $(rid);
              // The new element has a matching id in the data result
              d = d.find(rid);
              if (targets.length === 0) console.log('WARN: [data-replace-element-id="' + rid + '"] returns no targets');
            } else {
              if (isform.length == 1 && formcontainer.length == 1) {
                if (formcontainer.attr('data-subscription') == di) var targets = formcontainer;
                else var targets = formcontainer.find('[data-subscription="' + di + '"]');
              } else {
                var targets = $('[data-subscription="' + di + '"]');
              }

              if (targets.length === 0) console.log('WARN: [data-subscription="' + di + '"] returns no targets');
            }

            if (isform.length == 1) data.form_data = _fpa.form_utils.data_from_form(isform);

            var res = {};
            res[di] = d;
            targets.each(function () {
              var $target = $(this);
              // If a subscription was inside an element that has already been replaced, just return
              if ($target.parents('body').length === 0) return;

              // By default, These preprocessors are defined on the target element, not the trigger,
              // so each target is treated differently.
              var pre = $target.attr('data-preprocessor');
              // NOTE: the target element may be replaced through these functions
              // $(this) is used on each to ensure that the latest target is used for each call
              _fpa.do_preprocessors(pre, $(this), data);
              put_in_position($(this), d);
              _fpa.do_postprocessors(pre, $(this), data);
              updated++;
            });
          });

          if (updated === 0) {
            var $trigger = $(this);
            var target = $trigger.attr('data-result-target');
            if (target) {
              // These preprocessors are defined on the triggering element (often a link)
              // rather than an updated block (since there was no updated block)
              var pre = $trigger.attr('data-preprocessor');

              // NOTE: the target element may be replaced through these functions
              // $(target) is used on each to ensure that the latest target is used for each call
              _fpa.do_preprocessors(pre, $(target), data);
              put_in_position($(target), html);
              _fpa.do_postprocessors(pre, $(target), data);
            }
          }
        }
        window.setTimeout(function () {
          $('.view-template-created').removeClass('view-template-created');
        }, 1)
      })
      .on('ajax:error', function (e, xhr, status, error) {
        var block = $(this);
        _fpa.clear_flash_notices();
        _fpa.ajax_done(block);
        console.error(`ajax:error - ${status}`)

        $('.ajax-clicked-running').removeClass('ajax-clicked-running').blur();

        if (status != 'abort') {
          var j = xhr.responseJSON;
          var is_authenticity_token_error = xhr.status === 403 &&
            xhr.getResponseHeader &&
            xhr.getResponseHeader('X-ReStructure-Error') === 'invalid-authenticity-token';
          if (xhr.status === 422 || is_authenticity_token_error) {
            _fpa.form_utils.set_field_errors(block, j);
            var is_refresh_fallback = false;
            if (j) {
              var msg = '<p>Could not complete action:</p>';
              msg += _fpa.format_message(j);
            } else {
              j = xhr.responseText;
              if (j) var msg = '<div>' + j + '</div>';
              else {
                var msg =
                  '<p>Could not complete action. Please <a href="#" class="flash-refresh-page">refresh the page</a> and try again.</p>';
                is_refresh_fallback = true;
              }
            }
            console.error(`xhr status - ${xhr.status} - ${msg}`)

            var warning = _fpa.flash_notice(msg, 'warning');
            if (is_refresh_fallback && warning) {
              warning.find('a.flash-refresh-page').on('click', function (ev) {
                ev.preventDefault();
                window.location.reload();
              });
            }
          } else {
            if (j) {
              msg = _fpa.format_message(j);
            } else if (xhr.responseText && xhr.responseText[0] != '<') {
              msg = xhr.responseText;
            } else {
              switch (xhr.status) {
                case 502:
                case 503:
                  msg = 'The server is currently unavailable. Please wait 60 seconds then try again.';
                  break;
                case 500:
                  msg = 'The server reported an error. Please contact the administrator if this continues.';
                  break;
                case 400:
                  msg = 'A bad request was made.';
                  break;
                case 401:
                  msg = 'Unauthorized access to the requested resource. Please ensure you are logged in or have the necessary permissions.';
                  break;
                case 403:
                  msg = 'Forbidden access to the requested resource. Please refresh the page and try again.';
                  break;
                case 404:
                  msg = 'The requested resource could not be found.';
                  break;
                default:
                  msg = 'An error occurred. Possibly the server is currently unavailable. Please wait 60 seconds then try again';
                  break;
              }
            }
            console.error(`message - ${msg}`)

            _fpa.flash_notice(msg, 'danger');
          }
        }

        _fpa.postprocessors.after_error(block, status, error);

        $('.ajax-running').removeClass('ajax-running');
      })
      .addClass('attached');

    _fpa.state.remotes_setup = true;
  },

  display_result: function (block, data, t_abs_force, alt_data_key) {
    if (!t_abs_force) {
      if (block.hasClass('new-block')) {
        block.html('');
      }

      if (data.length === 0) console.debug('No data to display')
      // Run through the top level of data to pick the keys to look for in element subscriptions
      for (var di in data) {
        if (di == 'multiple_results') {
          console.debug('multiple results specified')
          continue;
        }

        if (data.hasOwnProperty(di)) {
          var res = {};
          var d = data[di];

          // DOM attribute targeting
          // will only use the following targets
          // Certain refinements to each of these are identified through additional markup, specified below
          var targets = $(
            '[data-sub-item="' +
            di +
            '"], [data-sub-list="' +
            di +
            '"] [data-sub-item], [data-item-class="' +
            di +
            '"]'
          );

          res[di] = d;

          if (targets.length === 0) console.debug(`no targets found for ${di}`)
          targets.each(function () {
            var $this = $(this);
            var use_data = res;
            var dsid = $this.attr('data-sub-id');
            var dst = $this.attr('data-sub-item');
            // data-item-class is used for activity logs that gain the step type in the data-sub-item, breaking the matching
            // data-item-class is the plain class name
            var dsc = $this.attr('data-item-class');
            if (dsid && (dst || dsc)) {
              use_data = null;
              // Optionally use a different ID attribute (such as master_id) for the following listeners
              var dsfor = $this.attr('data-sub-for');
              if (!dsfor) dsfor = 'id';

              // Check if we should be looking in the root of the data, rather than in the items
              // This special case only kicks in when the triggered block has the attribute data-sub-for-root
              // It allows for processing of groups of items with a 'master key' specified by the combo sub-for-root (naming the key) and
              // sub-id (specifying the value of that key), rather than just responding to individual items in the data.
              // Typical markup is:
              // <span data-sub-for-root="master_id" data-sub-id="234" data-sub-item="trackers" ...>{{trackers.length}}</span>
              // which responds to a data response like:
              // {master_id: 234, trackers: [{},{},{}]}
              // Since this will only respond to master_id == 234 and a root element 'trackers', we can be quite specific in the data
              // we respond to, while general enough that we can broadly listen to meaningful results.
              // As this sends the full set of data, it is especially for counters and handlers of arrays of elements
              var dsforroot = $this.attr('data-sub-for-root');
              if (dsforroot) {
                if (data[dsforroot]) {
                  item_data = data;
                  // if the returned data has the specified attribute in its root
                  // and also has the specified data-sub-item attribute
                  if (item_data[dsforroot] === +dsid && item_data[dst]) {
                    use_data = {};
                    use_data = item_data;
                  }
                }
              } else if (d && d[dsfor]) {
                // Another special case when we are looking just for elements that match the item type
                // (forced back into the data at the start of response handling) and either the
                // id or the attribute specified by data-sub-for
                // For example:
                // <div data-sub-for="master_id" data-sub-id="789" data-sub-item="player_info">
                // which would respond to the data
                // {master_id:789, player_info:{<this data gets passed>}, player_contact:{} }
                // This listener is looking for individual player_info records with a specific 'master key', and passing just
                // the content of that data to the template.
                // Note that we underscore the item_type, since this handles the compounded parent/item_type
                // results for 'works_with_item' classes
                item_data = d;
                var matching_data_sub_item = alt_data_key;
                if (!matching_data_sub_item && item_data.item_type) matching_data_sub_item = item_data.item_type.underscore();
                if (item_data[dsfor] === +dsid) {
                  if (matching_data_sub_item == null) {
                    use_data = {};
                    use_data[dst] = item_data;
                  } else if (matching_data_sub_item === dst) {
                    use_data = {};
                    use_data[dst] = item_data;
                  } else if (matching_data_sub_item === dsc) {
                    use_data = {};
                    use_data[dsc] = item_data;
                    use_data[dst] = item_data;
                  }
                }
              } else if (d) {
                // The least specific case is to run through the array of data elements, having
                // id or the attribute specified by data-sub-for, and seeing whether any
                // match the specified value
                // This is a simple case:
                // <div data-sub-item="player_contact" data-sub-id="456" ...>
                // which will match data like this:
                // {player_contact: {id: 456, <this data>}, player_info: {id: 888, <not this data>} }
                // and will pass just the matched item to the template
                for (var g in d) {
                  var item_data = d[g];
                  if (
                    item_data &&
                    typeof item_data != 'string' &&
                    item_data[dsfor] === +dsid &&
                    item_data.item_type === dst
                  ) {
                    use_data = {};
                    use_data[dst] = item_data;
                  }
                }
              }
            }
            else {
              console.debug('not using the data sub id matcher')
            }

            // We got a usable result, so display it (according to the rule that
            // we can't overwrite a block previously processed in this request)
            if (use_data) {
              var dt = $this.attr('data-template');
              var pre = $(this).attr('data-preprocessor');
              if (!dt) {
                console.log('WARN: no data-template template name found');
                console.log($this);
              }
              var prom = _fpa.view_template($this, dt, use_data, null, pre);
              console.debug('promising to view template')
              prom.then(function () {
                console.debug('promise of view template resolved')
                _fpa.try_app_post_callback($this);
              });
            }
            else {
              console.debug('no usable data')
            }
          });
        }
      }
    }
    else {
      console.log('t_abs_force was set')
    }
    window.setTimeout(function () {
      $('.view-template-created').removeClass('view-template-created');
    }, 1)
  },

  // Enable a long running ajax request to be canceled
  cancel_remote: function () {
    if (_fpa.remote_request) {
      console.log('Cancel requested');

      _fpa.remote_request.abort();

      _fpa.ajax_canceled(_fpa.remote_request_block);
      _fpa.remote_request_block = null;
      _fpa.remote_request = null;
      _fpa.state.search_running = false;
    }
  },

  // Display Rails style flash notices in response to Ajax events (or any other Javascript that wishes to use this mechanism)
  flash_notice: function (msg, type) {
    if (!type) type = 'info';
    if (!msg || msg == '') return;

    if (msg.indexOf('password is not correct. Account has been locked.') > 0) {
      window.location.href = '';
      return;
    }

    var a = `<div class="alert alert-${type}" data-severity="${type}" role="alert">`;
    a +=
      '<button type="button" class="close" data-dismiss="alert" aria-label="Close"><span aria-hidden="true">&times;</span></button>';
    if (type == 'error' || type == 'danger') {
      var msg_safe = $('<div/>').text(msg).html();
      a += msg_safe.replace(/\n/g, '<br/>');
    } else {
      a += msg.replace(/\n/g, '<br/>');
    }
    a += '</div>';

    var alert = $(a);
    $('.flash').append(alert);
    _fpa.timed_flash_fadeout();
    return alert;
  },

  timed_flash_fadeout: function () {
    window.setTimeout(function () {
      $('.alert-info').fadeOut(1000);
    }, 6000);
  },
  clear_flash_notices: function (type) {
    if (!type) type = '';
    else type = '.alert-' + type;
    $('.flash div.alert' + type).remove();
  },

  // Show a bootstrap style modal dialog
  show_modal: function (message, title, large, add_class, modal_index, callback) {
    if (!modal_index) modal_index = '';
    var pm = $(`#primary-modal${modal_index}`);
    var t = pm.find('.modal-title');
    var m = pm.find('.modal-body');
    t.html('');
    m.html('');

    if (title) t.html(title);
    if (message) m.html(message);

    // Reset the class to the original
    var md = pm.find('.modal-dialog')
    md.prop('class', 'modal-dialog')

    if (large && large == 'md') md.removeClass('modal-lg').addClass('modal-md');
    else if (large) md.removeClass('modal-md').addClass('modal-lg');
    else md.removeClass('modal-lg').removeClass('modal-md');

    if (add_class)
      md.addClass(add_class);

    pm.on('hidden.bs.modal', function () {
      m.html('');
      _fpa.utils.scrollTo(0, 0, 0, m)
      var riomc = $('.refresh-item-on-modal-close').first();
      if (riomc.length) {
        riomc.parents('.common-template-item').last().find('a.refresh-item').click();
        riomc.removeClass('refresh-item-on-modal-close');
      }

      if ($('.modal.was-in').length == 0) {
        $('body').removeClass('table-results');
        $('html').css({ overflow: 'auto' });
        _fpa.reports.reset_window_scrolling();
        if (_fpa.state.scroll_pos_before_modal != null)
          _fpa.utils.scrollTo(_fpa.state.scroll_pos_before_modal, 0, 0, $(document));
      }

      pm.off('shown.bs.modal');
      pm.off('hidden.bs.modal');
    });

    _fpa.state.scroll_pos_before_modal = $(document).scrollTop();

    pm.modal('show');

    pm.on('shown.bs.modal', function () {
      _fpa.utils.scrollTo(0, 0, 0, m)
      $('html').css({ overflow: 'hidden' });
      if (callback) callback(m);
    })

    if (modal_index) {
      // Hide a previously shown modal back, but not the one we're currently showing
      $('.modal.in').not(pm).removeClass('in').addClass('was-in');

      pm.on('click.dismiss.bs.modal', `[data-dismiss="modal${modal_index}"]`, function () {
        _fpa.hide_modal(modal_index);
      })
    }


    return pm;
  },

  hide_modal: function (modal_index) {
    if (!modal_index) modal_index = '';
    var pm = $(`#primary-modal${modal_index}`);

    if (pm.hasClass('was-in')) return;

    var t = pm.find('.modal-title');
    var m = pm.find('.modal-body');
    _fpa.utils.scrollTo(0, 0, 0, m);

    t.html('');
    m.html('');
    pm.modal('hide');

    // Put a previously shown modal back
    window.setTimeout(function () {
      $('.modal.was-in').removeClass('was-in').addClass('in');
    }, 300)
  },

  format_message: function (j) {
    var msg = '';
    var msgar = [];
    for (var i in j) {
      if (j.hasOwnProperty(i)) {
        if (i.match && i.match(/^(all|any|not_all|not_any)(?![a-zA-Z])/)) continue;

        var partmsg = j[i];
        if (partmsg.join) partmsg = partmsg.join("\n")
        var show_msg;
        if (partmsg.indexOf('invalid_error_message') < 0) {
          show_msg = `${i.replace(/_/g, ' ')} ${partmsg}`
        }
        else {
          show_msg = partmsg.replaceAll('invalid_error_message:', '')
        }
        msgar.push(show_msg);
      }
    }
    msg = msgar.join(' \n');
    return msg;
  },


  get_item_by: function (attr, obj, evid) {
    for (var pi in obj) {
      if (obj.hasOwnProperty(pi)) {
        var p = obj[pi];
        if (p[attr] == evid) {
          return p;
        }
      }
    }
  },

  // Get array of items from cached data (basically equivalent of .map function) based on attribute and value
  get_items_by: function (attr, obj, evid) {
    var res = [];
    for (var pi in obj) {
      if (obj.hasOwnProperty(pi)) {
        var p = obj[pi];
        if (p[attr] == evid) {
          res.push(p);
        }
      }
    }
    return res;
  },

  // Get array of items from cached data based on attribute and value
  // returning a hash array key set from the index_attr
  // For example:
  // _fpa.get_items_as_hash_by('item_type', pe, "activity_log__bhs_assignment_select_result", 'value');
  // returns:
  // {complete: {…}, in progress: {…}}
  get_items_as_hash_by: function (attr, obj, evid, index_attr) {
    var res = {};
    for (var pi in obj) {
      if (obj.hasOwnProperty(pi)) {
        var p = obj[pi];
        if (p[attr] == evid) {
          res[p[index_attr]] = p;
        }
      }
    }
    return res;
  },

  catch_page_transition: function (callback) {
    _fpa.page_transition_callback = callback;
    $('body').addClass('prevent-page-change');
  },

  default_page_transition: function () {
    _fpa.page_transition_callback = null;
    $('body').removeClass('prevent-page-change');
  },

  load_template_version: function (template_version, rails_env, rebuild) {
    var url = `/pages/${template_version}/template`;
    var query = [];
    // The template body carries the CSP nonce of the session, so the session key gives each sign in its own
    // URL and the browser cache never serves a body stamped for an earlier session.
    var session_key = _fpa.template_config_session_key();
    if (typeof session_key === 'string' && session_key.length > 0) {
      query.push('s=' + encodeURIComponent(session_key));
    }
    if (rebuild) {
      query.push('rebuild=true');
      _fpa.status.pending_template_retrieves = (_fpa.status.pending_template_retrieves || 0) + 1;
    }
    if (query.length) {
      url += '?' + query.join('&');
    }

    $.get({ url: url, cache: !rebuild }).done(function (data) {
      // A full HTML document (such as a sign-in page after a redirect) is not a template fragment.
      // Appending it would duplicate the whole page and re-run the app scripts.
      if (typeof data === 'string' && /<(!doctype|html)\b/i.test(data)) {
        console.error('Template response was a full page, not a template fragment', url);
      } else {
        // Inject the template HTML into the page and run any included scripts.
        // Inline scripts in the appended HTML call retrieve_requested_handlebars_templates,
        // which increments pending_template_retrieves before starting async AJAX.
        $('body').append(data);
      }

      // Wait for all pending multi file AJAX requests to complete before
      // marking templates as loaded. This prevents the splash guard from
      // being removed before templates are available for rendering.
      function waitForPendingRetrieves() {
        if (_fpa.status.pending_template_retrieves > 0) {
          window.setTimeout(waitForPendingRetrieves, 10);
        } else {
          _fpa.status.loaded_templates = true;
          _fpa.one_time_setup();
        }
      }
      window.setTimeout(waitForPendingRetrieves, 1);
    }).fail(function (jqXHR, textStatus, errorThrown) {
      console.log(jqXHR, textStatus, errorThrown);
      if (!rebuild && !_fpa.status.template_rebuild_attempted && _fpa.state.template_version) {
        _fpa.status.template_rebuild_attempted = true;
        _fpa.load_template_version(_fpa.state.template_version, rails_env, true);
        return;
      }
      if (rails_env != 'test') {
        _fpa.flash_notice('The page failed to load correctly. Please refresh to try again.', 'danger');
        $('body').removeClass('status-compiling initial-compiling').addClass('status-failed-compilation');
      }
      _fpa.cache.clean();
    }).always(function () {
      if (rebuild) _fpa.status.pending_template_retrieves--;
    });
  },


  one_time_setup: function () {
    if (_fpa.status.one_time_setup_run || !_fpa.status.loaded_templates || !_fpa.status.html_ready) return;

    _fpa.status.one_time_setup_run = true;
    _fpa.compile_templates();
    // Mark compilation complete - splash guard is removed only after all templates are loaded
    $('body').removeClass('status-compiling initial-compiling').addClass('status-compiled');
    _fpa.reset_page_size();
    _fpa.loaded.default();
  },

  retrieve_requested_handlebars_templates: function (url, rails_env, file_id) {
    // Track pending multi file AJAX requests so load_template_version knows
    // when all templates have been fetched before removing the splash guard.
    _fpa.status.pending_template_retrieves = (_fpa.status.pending_template_retrieves || 0) + 1;

    // Use $.ajax with dataType 'script' to fetch and execute the precompiled template JavaScript
    // $.getScript disables caching by default, so we use $.ajax directly
    $.ajax({
      url: url,
      dataType: 'script',
      cache: true
    }).done(function () {
      // Script executed - templates are now registered, just need to compile them
      _fpa.compile_templates();
      $('body').addClass(`loaded-templates--${file_id}`);
      _fpa.status.pending_template_retrieves--;
    }).fail(function (jqXHR, textStatus, errorThrown) {
      console.log(jqXHR, textStatus, errorThrown);
      _fpa.status.pending_template_retrieves--;
      if (!_fpa.status.template_rebuild_attempted && _fpa.state.template_version) {
        _fpa.status.template_rebuild_attempted = true;
        _fpa.load_template_version(_fpa.state.template_version, rails_env, true);
        return;
      }
      if (rails_env != 'test') {
        _fpa.flash_notice('The requested templates failed to load correctly. Please refresh to try again.', 'danger');
        $('body').removeClass('status-compiling initial-compiling').addClass('status-failed-compilation');
      }
      _fpa.cache.clean();
    });
  },

  initialize_app: function () {

    var current_user = _fpa.state.current_user, current_admin = _fpa.state.current_admin,
      controller_name = _fpa.state.controller_name, action_name = _fpa.state.action_name;

    if (_fpa.state.current_user) {
      window.localStorage.setItem('session_app_type_id', _fpa.state.current_user.app_type_id);
    }
    _fpa.setup_ajax_state_updates();
    _fpa.loaded.preload();
    _fpa.handle_remotes();
    if (current_user || current_admin) {

      // The sign-in pages do not need the template, and loading it would refresh a session that is still signed in
      if (current_user && current_user.app_type_id && !(controller_name == 'app_types' && action_name == 'upload') &&
        controller_name != 'sessions') {
        // On admin pages the main template can be very large and slow to
        // compile, but the admin UI does not actually depend on it. Load it
        // in the background and immediately mark templates as loaded so the
        // "loading..." splash guard is removed as soon as the HTML is ready.
        // See issue #1181.
        if (_fpa.state.is_admin_page) {
          _fpa.status.loaded_templates = true;
        }
        _fpa.load_template_version(_fpa.state.template_version, _fpa.state.rails_env);


      }
      else {
        _fpa.cache.clean();
        window.setTimeout(function () {
          _fpa.status.loaded_templates = true;
          _fpa.one_time_setup();
        }, 1);

      }

      $('html').ready(function () {
        _fpa.status.html_ready = true;
        _fpa.one_time_setup();
      });
    }

    if (controller_name == 'sessions') {
      $('html').ready(function () {
        _fpa.loaded.login();
      });
    }

    if (controller_name == 'registrations') {
      $('html').ready(() => {
        _fpa.loaded.registrations();
      });
    }

  }

};

/* Pre and Post processors for Ajax requests */
/* */
_fpa.preprocessors = {
  before_all: function (block) {
    _fpa.reports.get_results_block().removeClass('search-status-abort search-status-error search-status-done');

    _fpa.form_utils.on_form_submit(block);

    // Mark the block a form was within, to make scrolling more reliable
    // Allow class force-form-block to be specified to handle specific embedded forms
    if (block.is('form')) {
      var b = block.parents('.common-template-item, .new-block, .force-form-block').not('.no-processed-scroll').first();
      if (b.hasClass('new-block')) {
        var cti = b.parents('.common-template-item').first();
        if (cti.length) {
          // There is a surrounding common-template-item block, so it is possible this was
          // an embedded or add model reference form.
          b = cti;
        }
        else {
          // No surrounding, so just head back to the parent.
          b = b.parent();
        }
      }
      $('.postprocessed-scroll-here').removeClass('postprocessed-scroll-here');
      b.addClass('postprocessed-scroll-here');
    }

    block
      .parent()
      .find('[data-preprocessor="embedded_report"]')
      .not('.er-attached')
      .on('ajax:success', function () {
        if ($(this).parents('.allow-refresh-item-on-modal-close').length) {
          $(this).addClass('refresh-item-on-modal-close');
        }
      })
      .addClass('er-attached');
  },

  default: function (block, data, has_preprocessor) {
    _fpa.preprocessors.dynamic_block_references(block, data)
  },
};

_fpa.postprocessors = {
  default: function (block, data, has_postprocessor) {
    _fpa.app_paths.normalize_rendered_paths(block);
    _fpa.processor_handlers.form_setup($('form'));

    _fpa.reports.get_results_block().addClass('search-status-done');

    if (!$('body').hasClass('fixed-overlay') && !$('body').hasClass('modal-open')) {
      if (
        $('body').hasClass('user_page') &&
        $('body').hasClass('show') &&
        $('#master_results_block #results-accordion, .no-table-results, .no_results_scroll').length == 0
      ) {
        $('body').addClass('table-results');
        $('html').css({ overflow: 'hidden' });
        _fpa.reports.window_scrolling();
      } else {
        $('body').removeClass('table-results');
        $('html').css({ overflow: 'auto' });
        _fpa.reports.reset_window_scrolling();
      }
    }

    // Allow easy default processing where not already performed by the postprocessor
    if (!has_postprocessor) {
      _fpa.form_utils.format_block(block);
    }
    _fpa.form_utils.setup_dialog_before_buttons(block);

    $('.format-block-on-expand')
      .not('.attached-expander-format')
      .on('shown.bs.collapse', function () {
        _fpa.form_utils.format_block($(this));
      })
      .addClass('attached-expander-format');

    if (block.hasClass('new-block') && !block.is(':visible')) {
      block.show();
      window.setTimeout(function () {
        _fpa.form_utils.format_block(block);
      }, 200);
    }

    // Add handler for "select or add" model reference field
    block
      .find('.select-ref-to-record')
      .not('.attached-handler')
      .change(function () {
        var val = $(this).val();
        var selform = $(this).parents('form').first();
        var lg = selform.siblings().not('.new_select_reference').first();
        if (!val || val == '') {
          selform.find('.submit-action-container').addClass('hidden');
          lg.slideDown('fast');
        } else {
          selform.find('.submit-action-container').removeClass('hidden');
          lg.slideUp('fast');
        }
      })
      .addClass('attached-handler');

    var item_key;
    for (item_key in data) {
      if (data.hasOwnProperty(item_key) && item_key != '_control') break;
    }

    // Force a reload of the container if a referenced form is created or updated.
    // This can be disabled by adding a class to the parent: prevent-reload-on-reference-save
    var di = data[item_key];
    if (di && (di._created || di._updated) && block.parents('.prevent-reload-on-reference-save').length === 0) {
      var drf = di.referenced_from;
      if (drf && drf.length > 0) {
        for (var i in drf) {
          if (drf.hasOwnProperty(i) && drf[i].from_record_type_us)
            _fpa.send_ajax_request(
              _fpa.app_paths.app_path('/masters/' +
              drf[i].from_record_master_id +
              '/' +
              drf[i].from_record_type_us.replace('__', '/') +
              's/' +
              drf[i].from_record_id)
            );
        }
      }
    }

    // Handle conditional form fields
    if (data.form_data) {
      var form_data = data.form_data;
      _fpa.form_utils.init_edit_form_show_if_triggers(block);

      for (var fe in form_data) {
        if (form_data.hasOwnProperty(fe)) {
          form_data[fe].current_mode = 'edit';
          _fpa.show_if.methods.show_items(block, form_data[fe]);
        }
      }
    } else if (di) {
      if (di.length) {
        for (var i = 0; i < di.length; i++) {
          if (di[i] && di[i].item_type) {
            var dii = di[i];
            var fit = dii.item_type;
            if (dii.option_type && dii.option_type != 'default') fit += '_' + dii.option_type;
            var sub_block = block.find(
              '.common-template-item[data-sub-item="' + fit + '"][data-sub-id="' + dii.id + '"]'
            );
            if (!sub_block.length) {
              // Records using an option type may be rendered in blocks identified by the base
              // item type name rather than the option type specific name
              sub_block = block.find(
                '.common-template-item[data-sub-item="' + dii.item_type + '"][data-sub-id="' + dii.id + '"]'
              );
            }
            dii.current_mode = 'show';
            _fpa.show_if.methods.show_items(sub_block, dii);
          }
        }
      } else {
        di.current_mode = 'show';
        _fpa.show_if.methods.show_items(block, di);
      }
    }

    // Scroll to block a form was within, rather than some random location that may have been triggered by another ajax event
    var h = $('.postprocessed-scroll-here');
    if (h.length > 0) {
      // Scroll if necessary
      h.removeClass('postprocessed-scroll-here');

      var rect = h.get(0).getBoundingClientRect();
      var not_visible = !(rect.top >= 0 && rect.top <= $(window).height() / 2);
      if (not_visible) {
        window.setTimeout(function () {
          if (!h.hasClass('prevent-scroll')) _fpa.utils.scrollTo(h, 200, -50);
        }, 300);
      }
    }

    // Allow an auto click to be made on elements in the newly loaded block
    block
      .find('.on-postprocess-click')
      .not('.auto-clicked, .ajax-running')
      .addClass('auto-clicked')
      .each(function () {
        var el = $(this);
        window.setTimeout(function () {
          el.click();
        });
      });

    if (di && typeof di == 'object') _fpa.postprocessors.info_update_handler(block, di);

    block.find('pre code').each(function () {
      hljs.highlightBlock($(this)[0]);
    });

    // Note: .show-in-modal[data-content-el] elements are handled by a delegated
    // event handler in _fpa_loaded.js to ensure they work after AJAX updates.

  },

  modal_pi_search_results_template: function (block, data) {
    window.setTimeout(function () {
      _fpa.form_utils.format_block(block);

      _fpa.masters.switch_id_on_click(block);
      _fpa.masters.init_switchable_ids(block);

      _fpa.form_utils.on_open_click(block);
    }, 30);

    $('a.modal-expander')
      .click(function (ev) {
        ev.preventDefault();
        var id = $(this).attr('href');

        $(id).on('shown.bs.collapse', function () {
          _fpa.form_utils.format_block($(this));

          _fpa.utils.scrollTo($(this), 200, -50);

          $(this).off('shown.bs.collapse');
        });
      })
      .addClass('attached-me-click');
  },
  search_action_template: function (block, data) {
    // If we show a list of IDs rather than actual search results then collapse the forms to avoid confusion.
    // We don't just click though, since that hides flash messages too fast
    if (data.search_action == 'MSID') {
      var dtte = $('.advanced-form-selections [data-toggle="collapse"]').not('.collapsed, .prevent-list-collapse');

      var dtt = dtte.attr('data-target');
      if (dtt && dtt != '') {
        var dt = $(dtt);
        dt.collapse();
      }
    }
  },

  // On load of a specific master record when a list item is expanded
  master_main_template: function (block, data) {
    _fpa.form_utils.format_block(block);

    _fpa.postprocessors.show_external_links(block, data);

    _fpa.postprocessors.tracker_notes_handler(block);
    _fpa.postprocessors.tracker_item_link_hander(block);

    _fpa.postprocessors.tracker_events_handler(block, data);

    _fpa.postprocessors.extras_panel_handler(block);
    _fpa.postprocessors.configure_master_tabs(block);

    block.addClass('loaded-master-main');
  },

  // On load of the full list of master records
  search_results_template: function (block, data) {

    _fpa.postprocessors.setup_masters_state(data);

    // Ensure we format the viewed item on expanding it
    _fpa.masters.switch_id_on_click(block);
    _fpa.masters.init_switchable_ids(block);
    if (data.masters && data.masters.length < 5) {
      _fpa.form_utils.format_block(block);
      _fpa.postprocessors.show_external_links(block, data);
      _fpa.postprocessors.tracker_notes_handler(block);
      _fpa.postprocessors.tracker_item_link_hander(block);
    }

    if (data.masters && data.masters.length === 1) {
      _fpa.postprocessors.tracker_events_handler(block, data);
      _fpa.postprocessors.extras_panel_handler(block);
      _fpa.postprocessors.configure_master_tabs(block);
    }

    $('a.master-expander')
      .click(function (ev) {
        ev.preventDefault();
        var id = $(this).attr('data-target');

        $(id).on('shown.bs.collapse', function () {
          $('.selected-result').removeClass('selected-result');

          $('#' + $(this).attr('aria-labelledby')).addClass('selected-result');
          _fpa.form_utils.format_block($(this));

          _fpa.postprocessors.show_external_links($(this), data);

          _fpa.postprocessors.tracker_notes_handler($(this));
          _fpa.postprocessors.tracker_item_link_hander($(this));

          _fpa.postprocessors.tracker_events_handler($(this), data);

          _fpa.postprocessors.extras_panel_handler($(this));
          _fpa.postprocessors.configure_master_tabs(block);

          _fpa.utils.scrollTo($(this), 200, -50);

          $(this).off('shown.bs.collapse');
        });
      })
      .addClass('attached-me-click');

    var ext_id_list = null;
    var ext_id_field = null;
    for (var i in _fpa.state.crosswalk_attrs) {
      var field = _fpa.state.crosswalk_attrs[i];
      ext_id_list = $('#' + field + '_list').html();
      if (!ext_id_list) continue;
      ext_id_list = ext_id_list.replace(/ /g, '');
      ext_id_field = field;
      if (ext_id_list) break;
      ext_id_list = null;
      ext_id_field = null;
    }

    var master_id_list = $('#master_id_list').html();

    if ($('.no-search-in-master-record').length == 0) {
      const prevent = _fpa.state.app_configs.prevent_reload_master_list;

      // Get the active search tab name for the page title
      var active_search_tab = $('.search-selector-btn[aria-expanded="true"], .search-selector-btn.active, .search-selector-btn:not(.collapsed)').first();
      var search_type = active_search_tab.length ? active_search_tab.text().trim() : null;
      _fpa.page_title.for_search_results(search_type);

      if (master_id_list && master_id_list.replace(/ /g, '').length > 1) {
        if (prevent)
          window.history.pushState(
            { html: _fpa.app_paths.app_path('/masters/search?utf8=✓&nav_q_id=' + master_id_list), pageTitle: document.title },
            '',
            _fpa.app_paths.app_path('/masters/search?utf8=✓&nav_q_id=' + master_id_list)
          );
      } else if (ext_id_field && ext_id_list && ext_id_list.length > 1) {
        if (prevent)
          window.history.pushState(
            {
              html: _fpa.app_paths.app_path('/masters/search?utf8=✓&external_id[' + ext_id_field + ']=' + ext_id_list),
              pageTitle: document.title,
            },
            '',
            _fpa.app_paths.app_path('/masters/search?utf8=✓&external_id[' + ext_id_field + ']=' + ext_id_list)
          );
      } else {
        if (prevent)
          window.history.pushState({ html: _fpa.app_paths.app_path('/masters/search'), pageTitle: document.title }, '', _fpa.app_paths.app_path('/masters/search'));
      }
    }
  },

  show_external_links: function (block, data) {
    block.find('.external-links').not('.handled-elinks').each(function () {
      var id = $(this).attr('data-master-id');
      var master;
      if (data.player_info) master = { player_infos: [data.player_info] };
      else master = _fpa.get_item_by('id', data.masters, id);
      if (master) {
        var pi = master.player_infos[0];
        var html = _fpa.templates['external-links-template'](pi);
        $(this).html(html);
        $(this).addClass('in');
      }
    }).addClass('handled-elinks');
  },

  extras_panel_handler: function (block) {
    _fpa.form_utils.on_open_click(block);
  },

  configure_master_tabs: function (block) {
    block.find('.tabs-close-others a[aria-expanded]').click(function () {
      if ($(this).attr('aria-expanded') == 'true') return;

      $(this).addClass('tab-clicked-now')
      $(this).parents('.nav').first().find('a[aria-expanded="true"]').not('.tab-clicked-now').click();
      $(this).removeClass('tab-clicked-now')
    })
  },


  item_flags_result_template: function (block, d) {
    _fpa.form_utils.format_block(block);
    if (d.item_flags.update_action) {
      var master_id = d.item_flags.master_id;
      var t = '#trackers-' + master_id;

      var a = $('a.open-tracker[data-target="' + t + '"]');
      if (a && a[0]) {
        a[0].app_callback = function () {
          $(t).collapse('show');
        };
      }
      a.trigger('click.rails');
    }
  },

  // If an update has been made to a form, update the associated tracker item
  // so that the Record Updates information reflects the new data
  info_update_handler: function (block, d, no_scroll) {
    _fpa.form_utils.format_block(block);
    if (d.update_action) {
      var master_id = d.master_id;

      // automatically open the trackers planel
      var t = '#trackers-' + master_id;

      window.setTimeout(function () {
        var a = $('a.open-tracker[data-target="' + t + '"]');
        if (a && a[0]) {
          a[0].app_callback = function () {
            $(t).collapse('show');
          };
          a.trigger('click.rails');
        }
      }, 10);

      _fpa.form_utils.on_open_click($('#master-' + master_id + '-main-container'), 500);
    }
  },

  player_info_result_template: function (block, data) {
    var d = data;
    if (data.player_info) d = data.player_info;
    _fpa.postprocessors.info_update_handler(block, d);
    _fpa.postprocessors.show_external_links(block.parents('.panel').first(), data);
  },

  // player_contact_edit_form: function (block, data) {
  //   _fpa.form_utils.format_block(block);

  // },

  // Capture the master data into state for later use around the application
  // The layout of data is modelled partially on that provided by MessageTemplate.setup_data
  // allowing caption-before to function in 'show' mode
  setup_masters_state: function (data) {
    if (!data.masters || data.masters.length <= 0) return;

    _fpa.state.masters = {};
    data.masters.forEach(function (master) {
      if (master && master.id) {
        _fpa.state.masters[master.id] = Object.assign({}, master);
        if (_fpa.state.masters[master.id].player_infos) {
          _fpa.state.masters[master.id].player_info = _fpa.state.masters[master.id].player_infos[0];
          _fpa.state.masters[master.id].item = _fpa.state.masters[master.id].embedded_item;
        }
      }
    });
  },


  flash_template: function (block, data) {
    _fpa.timed_flash_fadeout();
  },

  after_error: function (block, status, error) {
    if (status == 'abort') {
      _fpa.reports
        .get_results_block()
        .html(
          '<h3  class="text-center"><span class="glyphicon glyphicon-pause search-canceled" data-toggle="popover" data-trigger="click hover" data-content="search paused while new entries are added"></span></h3>'
        )
        .addClass('search-status-abort');
      $('.search-canceled').popover();
    } else {
      var e = '';
      if (status) e = status;
      _fpa.reports.get_results_block().addClass('search-status-error');
      _fpa.processor_handlers.form_setup(block);
    }
  },
};

_fpa.processor_handlers = {
  form_setup: function (block) {
    _fpa.form_utils.setup_datepickers(block);
    _fpa.form_utils.mask_inputs(block);
    _fpa.postprocessors_reports.setup_code_editors(block);
  },

  label_changes: function (block) {
    block.find('.player-info-source_name small').each(function () {
      $(this).html('source');
    });
  },
};

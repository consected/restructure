_fpa.loaded.reports = function () {

  const $criteria_form = $('.report-criteria');
  _fpa.report_criteria.reports_form($criteria_form);
  $('.postprocessed-scroll-here').removeClass('postprocessed-scroll-here').addClass('prevent-scroll');

  // Update page title with report name
  var $report_title = $criteria_form.find('.report-criteria-block h1').first();
  if ($report_title.length) {
    // Get just the report name text (excluding any <small> tags)
    var report_name = $report_title.clone().children().remove().end().text().trim();
    if (report_name) {
      _fpa.page_title.for_report(report_name);
    }
  }

  // If this an editable data form, automatically submit it if there are no criteria fields to enter
  if ($('#editable_data').length == 1 && $('.report-criteria-fields').length >= 1)
    $('input[type="submit"][value="table"]').click();

  // Substitute list_id param into links in the report criteria containing :list_id
  // This only functions for full page reports, not embedded reports
  const $a_to_list = $criteria_form.find('a[href*=":list_id"]');
  const param_list_match = location.href.match(/\[list_id\]=(\d+)/);
  if ($a_to_list.length && param_list_match) {
    const param_list_id = parseInt(param_list_match[1]);

    $a_to_list.each(function () {
      var url = $(this).attr('href');
      url = url.replace(':list_id', param_list_id);
      $(this).attr('href', url);
    });
  }

};

_fpa.reports = {

  window_scrolling: function () {
    $('html').on('wheel', function (e) {
      // Let the previous results list scroll itself, rather than moving the page to the results
      if ($(e.target).closest('.filter-on__list').length) return;
      if (e.originalEvent.deltaY > 0 && $('.chosen-container-active').length == 0) {
        _fpa.reports.report_position_buttons('go-to-results');
        _fpa.reports.reset_window_scrolling();
      }
    });
  },
  reset_window_scrolling: function () {
    $('html').off('wheel');
  },
  report_position_buttons: function (to_loc, should_scroll) {
    should_scroll = should_scroll !== false;
    var sb = $('.show-results-btn');
    var rf = $('.back-to-search-form-btn');
    var new_report_results = $('.report-results-block.report-type-report');
    var new_report_show_buttons = new_report_results.find('.show-results-btn');
    if (sb.length == 0 && rf.length == 0) {
      return;
    }

    if (new_report_results.length > 0) {
      var report_id = new_report_results.first().closest('.report-container').attr('data-report-id');
      var report_forms = $('form.search_report[data-report-type="report"]');
      if (report_id) {
        report_forms = report_forms.filter(function () {
          return $(this).attr('data-report-id') === report_id;
        });
      }
      report_forms.attr('data-report-control-position', to_loc);
    }

    sb.not('.has-rsf-clicks').click(function (e) {
      e.preventDefault();
      _fpa.reports.report_position_buttons('go-to-results');
    }).addClass('has-rsf-clicks');
    rf.not('.has-rsf-clicks').click(function (e) {
      e.preventDefault();
      _fpa.reports.report_position_buttons('go-to-form');
    }).addClass('has-rsf-clicks');

    if (to_loc == 'go-to-results') {
      new_report_show_buttons.addClass('hidden');
      sb.hide();
      rf.show();
      if (should_scroll) {
        _fpa.reports.reset_window_scrolling();
        $.scrollTo('.report-results-block', 200);
      }
    }
    else if (to_loc == 'go-to-form') {
      new_report_show_buttons.removeClass('hidden report-results__show-btn--hidden').show();
      sb.show();
      rf.hide();
      if (should_scroll) {
        _fpa.reports.window_scrolling();
        $.scrollTo('#body-top', 200);
      }
    }
    // window.location.hash = '';
  },
  results_subsearch: function (block) {
    block.find('td[data-col-type^="search_reports_"]').not('.attached_report_search').each(function () {
      var dct = $(this).attr('data-col-type');
      if (!$(this).hasClass('attached_report_search') && dct.match(/search_reports_[0-9]+_.+/)) {
        var dct_parts = dct.split('_');

        var dct_field = dct_parts.slice(3).join('_');
        var dct_report = dct_parts[2];
        var dct_search = $(this).html().trim();

        var url = _fpa.app_paths.app_path("/reports/" + dct_report + ".json?&search_attrs[" + dct_field + "]=" + dct_search + "&commit=search");

        var new_l = $('<a href="' + url + '" data-remote="true" data-result-target="#modal_results_block" data-result-target-force="true" data-template="modal-pi-search-results-template" title="click to search">' + $(this).html() + '</a>');

        $(this).html(new_l);
        $(this).addClass('attached_report_search')
        new_l.click(function () {
          var h = '<div id="modal_results_block" class=""></div>';

          _fpa.show_modal(h, "Search results for " + dct_search, true);

        });
      }
    }).addClass('attached_report_search');
  },

  results_perform_action_link: function (block) {
    block.find('td[data-col-type^="perform action:"]').not('.attached_report_perform_action').each(function () {

      var dct = $(this).attr('data-col-type');

      var dct_parts = dct.split(':', 2);
      var dct_action = dct_parts[1];
      var orig_action = dct_parts[1];
      var dct_json = $(this).html();

      if (!dct_json || dct_json == '') return;

      var act_config = JSON.parse(dct_json);
      var base_url = act_config.perform_action;
      delete act_config.perform_action;

      if (act_config.label) {
        dct_action = act_config.label;
        delete act_config.label;
      }

      var params = {};
      for (var k in act_config) {
        if (act_config.hasOwnProperty(k)) {
          var v = act_config[k];
          if (base_url.indexOf('!' + k) >= 0) {
            base_url = base_url.replace('!' + k, v);
          }
          else {
            params[k] = v
          }
        }
      }

      var dctaus = 'report_' + orig_action.underscore();

      var pstring = $.param(params);

      var new_html = '<a href="' + base_url + '?' + pstring + '" target="report-perform-action" class="' + dctaus + '">' + dct_action + '</a>';

      $(this).html(new_html);

      if (orig_action.trim() == 'view file') {
        // Ensure that the viewer is set up with the user's capabilities to view and download
        var sv_opt = { allow_actions: null };
        sv_opt.allow_actions = _fpa.state.user_can;

        _fpa.secure_view.setup_links($(this), 'a.' + dctaus, sv_opt);
        $('a.' + dctaus).on('click', function (ev) {
          ev.preventDefault();
        });
      }



    }).addClass('attached_report_perform_action');

  },


  // Add checkboxes to a report table to allow individual items to be selected and
  // passed to the server for saving in a list model.
  // The SQL would include a field like this:
  // '{"field_name": "update_list[items][]", "value": {"list_id": "' || :list_id ||
  //   '","type":"datadic_variable", "id": ' || cb.id ||
  //   ', "from_master_id":-1, "init_value": ' ||
  //   case when coalesce(sel.id, 0) = 0 then 'false' else 'true' end
  //   || '}}'
  //   "select items: update list: data_requests_selected_attribs"
  //
  // To add multiple items in a single cell, change the JSON to an array of multiple items, something like the following.
  // Note a label entry is provided at the top level of each item to allow identification of what is being selected by the user.
  // '[{"field_name": "update_list[items][]", "label": "pick - ' || cb.name || '", "value": {"list_id": "' || :list_id ||
  //   '","type":"datadic_variable", "id": ' || cb.id ||
  //   ', "from_master_id":-1, "init_value": ' ||
  //   case when coalesce(sel.id, 0) = 0 then 'false' else 'true' end
  //   || '}}, ' ||
  //   '{"field_name": "update_list[items][]", "label": "alt pick - ' || cb.name || '", "value": {"list_id": "' || :list_id ||
  //   '","type":"datadic_variable", "id": ' || cb.alt_id  ||
  //   ', "from_master_id":-1, "init_value": ' ||
  //   case when coalesce(sel.id, 0) = 0 then 'false' else 'true' end
  //   || '}}'
  //   "select items: update list: data_requests_selected_attribs"


  results_select_items_for_form: function (block) {

    var dct;
    var dct_parts;

    var $outer = block.parents('.modal-body, body').first().parent();

    block.find('td[data-col-type^="chart:"]').not('.attached_report_chart').each(function () {

      var row = $(this).parent();
      var chart_dct = $(this).attr('data-col-type');

      // chart_dct_parts = chart_dct.split(':', 3);

      var chart_dct_json = $(this).html();

      if (!chart_dct_json || chart_dct_json == '') return;

      // Get values like "colval.xyz" for substitution
      var cols = chart_dct_json.match(/colval\.[a-zA-Z0-9_]+/g);

      if (cols) {
        for (var i = 0; i < cols.length; i++) {
          var c = cols[i];
          var cname = c.split('.')[1];
          var colval = row.find('td[data-col-type="' + cname + '"]').html();
          if (colval) {
            colval = colval.trim()
          } else {
            colval = null;
          }

          chart_dct_json = chart_dct_json.replace(c, colval);
        }
      }

      var chart_act_config = JSON.parse(chart_dct_json);

      chart_act_config.options = chart_act_config.options || {};
      // chart_act_config.options.legend = chart_act_config.options.legend || {display: false};

      var name = chart_act_config.label;
      var value = chart_act_config;

      var width = chart_act_config.width;
      var height = chart_act_config.height;

      if (width || height) {
        var fixed_size = true;
      }

      width = width || 100;
      height = height || 100;

      chart_act_config.options.responsive = !fixed_size;

      var new_html = $('<canvas width="' + width + '" height="' + height + '"></canvas>');

      $(this).html(new_html);

      var ctx = $(this).find('canvas');
      var myPieChart = new Chart(ctx, value);

      var head = $outer.find('th[data-col-type="' + chart_dct + '"]').not('.added-chart-legend');
      if (head.length > 0) {
        var headp = head.find('p.table-header-col-type');
        headp.html(name);
        head.addClass('no-sort added-chart-legend');
      }



    }).addClass('attached_report_chart');

    var cb_id = 0;

    block.find('.report-results-table-block td[data-col-type^="select items:"], .report-results-list-block div[data-col-type^="select items:"]').not('.attached_report_select_items').each(function () {

      dct = $(this).attr('data-col-type');

      dct_parts = dct.split(':', 3);

      // If this is a list view, use the <rldata> element for content
      var $el = $(this)
      if ($el.find('rldata').length) $el = $el.find('rldata')

      var dct_json = $el.html();

      if (!dct_json || dct_json.trim() == '') return;

      var act_configs = JSON.parse(dct_json);
      if (dct_json[0] == '{') {
        act_configs = [act_configs]
      }

      $el.html('');

      Object.values(act_configs).forEach((act_config) => {

        var name = act_config.field_name;
        var value = act_config.value;
        var checked = act_config.value.init_value ? 'checked="checked"' : ''
        var dis = act_config.disabled ? 'disabled="disabled"' : ''
        var h = `<input type="checkbox" class="report-file-selector" id="seicb-${cb_id}" name="${name}" ${checked} ${dis}/>`;
        var $h = $(h);
        $h.val(JSON.stringify(value));
        var $eldiv = $('<div class="report-sel-item-ind"></div>').appendTo($el);
        $eldiv.append($h);
        if (act_config.label) {
          var $label = `<label for="seicb-${cb_id}">${act_config.label}</label>`
          $eldiv.append($label);
        }
        cb_id++;
      })

    }).addClass('attached_report_select_items');

    if (!dct_parts) return;

    var dct_action = dct_parts[1].trim();
    if (dct_parts[2]) {
      var extra_val = dct_parts[2].trim();
    }

    var report_id = $outer.find('.report-container').first().attr('data-report-id');


    if (dct_action == 'download files') {
      var $f = $('<form id="itemselection-for-report" method="post" action="' + _fpa.app_paths.app_path('/nfs_store/downloads/multi') + '" target="download_files"><input type="hidden" name="nfs_store_download[container_id]" value="multi"><input name="authenticity_token" type="hidden" class="set-auth-token" value="" /></form>');
      _fpa.form_utils.set_auth_tokens($f);
      $f.on('submit', function (e) {
        e.preventDefault();
        _fpa.form_utils.set_json_array_param(
          $f, '.report-file-selector', 'nfs_store_download[selected_items_json]', true
        );
        _fpa.form_utils.set_auth_tokens($f);
        var $checkOnly = $('<input type="hidden" name="check_only" value="true">').appendTo($f);
        $.ajax({
          type: $f.attr('method') || 'POST',
          url: $f.attr('action'),
          data: $f.serialize(),
          dataType: 'json',
          global: false
        }).done(function (data) {
          $checkOnly.remove();
          if (data.action === 'background') {
            _fpa.flash_notice(data.message);
          } else if (data.action === 'download') {
            $f.removeAttr('target');
            $f[0].submit();
          } else {
            _fpa.flash_notice('The download request could not be processed.', 'danger');
          }
        }).fail(function (xhr) {
          $checkOnly.remove();
          var blocked_symlink = xhr && xhr.status === 409 && xhr.responseJSON &&
            xhr.responseJSON.blocked && xhr.responseJSON.reason === 'symbolic_link';
          if (blocked_symlink) {
            $f.removeAttr('target');
            $f[0].submit();
            return;
          }
          _fpa.flash_notice('The download request could not be processed. Please try again.', 'danger');
        });
      });
    }
    else if (dct_action == 'add to list') {
      var $f = $(`<form id="itemselection-for-report" method="post" action="${_fpa.app_paths.app_path(`/reports/${report_id}/add_to_list.json`)}" class="report-add-to-list" data-remote="true"><input type="hidden" name="add_to_list[list_name]" value="${extra_val}"></form>`);
    }
    else if (dct_action == 'update list') {
      var $f = $(`<form id="itemselection-for-report" method="post" action="${_fpa.app_paths.app_path(`/reports/${report_id}/update_list.json`)}" class="report-update-list" data-remote="true"><input type="hidden" name="update_list[list_name]" value="${extra_val}"></form>`);
    }
    else if (dct_action == 'remove from list') {
      var $f = $(`<form id="itemselection-for-report" method="post" action="${_fpa.app_paths.app_path(`/reports/${report_id}/remove_from_list.json`)}" class="report-remove-from-list" data-remote="true"><input type="hidden" name="remove_from_list[list_name]" value="${extra_val}"></form>`);

      var cblock = $outer.find('[data-result="#report-embedded"]').first();
      if (cblock.length == 0) cblock = $('body');

      cblock.find('#report_query_form').addClass('keep-notices');
      $f.on('ajax:success', function (e, data, status, xhr) {
        cblock.find('#report-form-submit-btn').addClass('keep-notices').click();
      });

    }
    var $fsels = $outer.find('.report-file-selector');
    var all_selected = ($fsels.filter(':checked').length > 0);
    var checked_attr = all_selected ? 'checked' : '';
    var init_label = all_selected ? 'unselect all' : 'select all'

    var b = `<span class="report-files-actions"><a id="report-select-all-files" data-select-all="select">select all</a> / <a id="report-unselect-all-files" data-select-all="unselect">unselect all</a></span><span class="report-files-actions-btn"><input id="submit-report-selections" type="submit" value="${dct_action}" class="btn btn-primary rep-sel-action-${dct_action.replace(' ', '-')}"/></span>`;
    var $t = $outer.find('table.report-table, .report-list[data-results-count]');
    $f.insertBefore($t);
    $t.appendTo($outer.find('#itemselection-for-report'));

    // On select all / unselect all
    // check or uncheck all the entries.
    // Briefly disable auto submit on the form, to avoid potentially
    // thousands of individual checkbox changes being submitted to the server.
    // Wait a moment then trigger the auto submit afterwards\
    $(document).off('click', '#report-select-all-files, #report-unselect-all-files');
    $(document).on('click', '#report-select-all-files, #report-unselect-all-files', function () {
      $f.addClass('report-select-prevent-auto-submit');
      const allels = $('.report-file-selector');
      const do_select = ($(this).attr('data-select-all') == 'select');
      if (do_select) {
        allels.attr('checked', true);
      }
      else {
        allels.attr('checked', null);
      }

      window.setTimeout(function () {
        $f.removeClass('report-select-prevent-auto-submit');
        _fpa.reports.submit_selections();
      }, 100);
    });

    // For any individual selector checkbox submit selection
    $(document).off('change', 'input.report-file-selector');
    $(document).on('change', 'input.report-file-selector', function () {
      window.setTimeout(function () {
        _fpa.reports.submit_selections();
      }, 100);
    });

    var res = $t.find('thead th').each(function () {
      if ($(this).find('p:first').html() == dct) {
        $(this).addClass('no-sort');
        $(this).append(b);
        $(this).attr('title', null);
      }
    });

    if (res.length === 0)
      $t.prepend(b);

    // Don't add the default item below for download files, since we don't want to add a null item to the request and
    // there is no need to be able to send an empty list request
    if (dct_action == 'download files')
      return;

    // Add a default item that will allow all items to be removed if needed. Without this, there must always be at least one
    // result sent.
    var $el = $outer.find('#seicb-0').clone();
    var jel = $el.val();
    //  If no results were returned, or all the fields were blank, return
    if (!jel) return;

    $el.prop('id', 'seicb-default');
    var defval = JSON.parse(jel);
    defval.id = null;
    defval.init_value = true;
    $el.val(JSON.stringify(defval));
    $el.attr('checked', true)
    $el.attr('disabled', null)
    $el.attr('class', 'report-file-selector-default')
    $el.hide();
    console.log($el);
    $outer.find('.report-files-actions').append($el);


  },

  // If the update list, add to list or remove from list submit buttons are 
  // hidden, and the form is not marked to prevent auto submit,
  // then submit the recent changes to the list
  submit_selections: function () {
    var $form = $('#itemselection-for-report');
    var $submit = $form.find('#submit-report-selections');

    if ($submit.is(':visible') || $form.hasClass('report-select-prevent-auto-submit')) {
      return;
    }

    $submit[0].click();

    var $modal = $form.parents('.modal').first();
    if ($modal.length) {

      $modal.not('.has-mfcbb-clear').on('hidden.bs.modal', function () {
        $modal.find('.modal-footer .modal-footer-caption-before-button').html('');
      }).addClass('has-mfcbb-clear');

      $modal.find('.modal-footer .modal-footer-caption-before-button').html('selected items automatically saved')
    }

  },

  run_autos: function (sel) {
    if (!sel) sel = '.report-auto';
    $(sel).each(function () {
      var t = $(this);
      var id = t.attr('data-report-id');
      _fpa.ajax_working(t);
      $.ajax({
        url: _fpa.app_paths.app_path('/reports/' + id + '.json?search_attrs=_use_defaults_'),
        success: function (data) {
          _fpa.ajax_done(t);
          var res;
          var sa;
          if (data && data.search_attributes) {
            sa = "";

            for (var i in data.search_attributes) {
              if (data.search_attributes.hasOwnProperty(i) && i !== 'ids_filter_previous' && i !== '_use_defaults_') {
                var d = data.search_attributes[i];
                sa += '<div class="report-search-attr"><span class="attr-label">' + i + '</span><span class="attr-val">' + _fpa.utils.pretty_print(d, { return_string: true }) + '</span></div>';
              }
            }

            //sa = JSON.stringify(data.search_attributes, null, '<div>  ').replace(/\{/g, '<div>  ').replace(/\}/g, '</div>').replace(/\"|\[|\]|/g, '').replace(/_/g ,' ');
          }
          if (data && data.results && data.results[0]) {
            // res = JSON.stringify(data.results, null, '  ').replace(/\{/g, '<div>  ').replace(/\},?/g, '</div>').replace(/\"|\[|\]|/g, '');
            var rcount = data.results.length;
            if (rcount == 1)
              res = rcount + ' result';
            else
              res = rcount + ' results';

          } else {
            res = '-';
          }
          t.find('.report-measure').html(res);
          if (sa)
            t.find('.report-search-attr').html(sa);
        }
      });

    });
  },

  get_results_block: function () {
    return $('#embed_results_block,#master_results_block').last();
  },

  custom_results_handling: function (block, data) {
    _fpa.reports_custom_handling.handle(block, data);
  }


};

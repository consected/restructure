_fpa.preprocessors_reports = {
  report_edit_form: function (block) {

    $('.report-item-edit').find('.report-edit-cancel').click();

  },

  embedded_report: function (block, data) {
    var h = '<div id="modal_results_block" class=""></div>';
    _fpa.show_modal(h, null, true);
  },

};

_fpa.postprocessors_reports = {

  table_cell_types: {
    trackers:
      { protocols: 'protocol_id', sub_processes: 'sub_process_id', protocol_events: 'protocol_event_id', users: 'user_id' },
    tracker_history:
      { protocols: 'protocol_id', sub_processes: 'sub_process_id', protocol_events: 'protocol_event_id', users: 'user_id' },
    masters:
      { accuracy_scores: 'rank' },
    player_infos:
      { accuracy_scores: 'rank', users: 'user_id' },
    player_contacts:
      { 'general_selections-item_type+player_contacts_rank': 'rank', users: 'user_id' },
    addresses:
      { 'general_selections-item_type+addresses_rank': 'rank', users: 'user_id' }
  },

  embedded_report: function (block, data) {
    _fpa.report_criteria.reports_form(block, data);
    block.find('[type="submit"].auto-run').not('.was-auto-run-clicked').addClass('was-auto-run-clicked').click();
    // Change the id, so that embedded report links inside the embedded report will function
    $('#modal_results_block').prop('id', 'modal_results_block_1')
  },

  /**
   * Postprocessor for embedded dynamic block links in reports.
   * Opens a modal dialog displaying a dynamic model or activity log record.
   * 
   * Supports two modes:
   * - Show mode: Displays the record in read-only view
   * - Edit mode: Opens the edit form directly (GitHub #325)
   *   When data-edit-mode="true", clicks the edit button and closes modal on save
   */
  report_embed_dynamic_block: function (block, data) {
    var modelName = block.attr('data-model-name');
    var hyphenatedName = modelName.hyphenate();
    var recordId = block.attr('data-id');
    var masterId = block.attr('data-master-id');
    var isEditMode = block.attr('data-edit-mode') === 'true';
    var targetBlockId = 'report-result-embedded-block';

    // Build the modal content container
    var modalContent = $(`<div id="${targetBlockId}-outer"><div id="${targetBlockId}" class="common-template-item index-1" data-model-data-type="dynamic_model" data-subscription="${hyphenatedName}-edit-form-${masterId}-${recordId}" data-template="${hyphenatedName}-result-template" data-item-class="dynamic_model__${modelName}" data-sub-item="dynamic_model__${modelName}" data-sub-id="${recordId}" data-item-id="" data-preprocessor="${modelName}_edit_form"></div></div>`);

    // If no content was loaded via AJAX, hide the modal and return
    if ($(block).contents().length === 0) {
      _fpa.hide_modal(1);
      return;
    }

    block.removeClass('sv-added-setup-links');
    _fpa.show_modal(modalContent, null, true, 'embedded-dynamic-block', 1);

    // Move content into modal and set up handlers
    window.setTimeout(function () {
      $(block).contents().appendTo(`#${targetBlockId}`);
      $(block).html('');

      window.setTimeout(function () {
        const $targetBlock = $(`#${targetBlockId}`);
        _fpa.form_utils.resize_labels($targetBlock, null, true);

        // Set up secure view links with user capabilities
        var secureViewOptions = { allow_actions: _fpa.state.user_can };
        _fpa.secure_view.setup_links($targetBlock, 'a.redcap-file-use-secure-view', secureViewOptions);

        // Handle edit mode: click edit button and set up save handler
        if (isEditMode) {
          _fpa.postprocessors_reports.setup_edit_mode($targetBlock);
        }
      }, 500);
    }, 500);
  },

  /**
   * Sets up edit mode behavior for an embedded block.
   * Clicks the edit button to open the form and closes modal on successful save.
   */
  setup_edit_mode: function ($targetBlock) {
    var editButton = $targetBlock.find('.edit-entity.glyphicon-pencil').first();
    if (editButton.length) {
      editButton.click();
    }

    // Close modal after successful form save
    $targetBlock.on('ajax:success', 'form', function () {
      window.setTimeout(function () {
        _fpa.hide_modal(1);
      }, 300);
    });
  },

  reports_form: function (block, data) {
    _fpa.report_criteria.reports_form(block, data);
  },
  // Show the report SQL in a read-only SQL editor. It is set up as the results render, and refreshed when its
  // collapsed section is shown, because CodeMirror cannot measure itself while hidden. Does nothing if CodeMirror is
  // not loaded (it is only loaded for admins on the user report page).
  setup_clean_sql: function (block) {
    if (typeof CodeMirror === 'undefined') return;

    block.find('.clean-sql').not('.clean-sql-formatted').each(function () {
      var section = $(this);
      var textarea = section.find('textarea.admin-clean-sql')[0];
      if (!textarea) return;

      var cm = CodeMirror.fromTextArea(textarea, {
        mode: 'text/x-sql',
        readOnly: true,
        lineNumbers: true,
        lineWrapping: true,
        viewportMargin: Infinity
      });
      cm.setSize('100%', '20vh');
      textarea.CodeMirror = cm;
      section.on('shown.bs.collapse', function () { cm.refresh(); });
    }).addClass('clean-sql-formatted');
  },

  // Code editor fields and read-only YAML result fields need CodeMirror, which is not loaded on every page. Load it
  // on demand and then set up each editor. The bundle and stylesheet URLs are data attributes on the editor or row.
  setup_code_editors: function ($container, visible_only) {
    var $editors = $container.find('textarea.code-editor, textarea.report-yaml__editor').not('.code-editor-formatted');
    // Hidden editors are set up when they are shown, so they are not created without a layout to draw in
    if (visible_only) $editors = $editors.filter(':visible');
    if ($editors.length === 0) return;

    var js_url = $editors.first().attr('data-codemirror-js') || $container.attr('data-codemirror-js');
    var css_url = $editors.first().attr('data-codemirror-css') || $container.attr('data-codemirror-css');
    _fpa.postprocessors_reports.load_codemirror(js_url, css_url)
      .done(function () {
        // Filter again: an overlapping call may have set up some of these editors while CodeMirror was loading
        $editors.not('.code-editor-formatted').each(function () {
          // The row may have been cancelled while CodeMirror was loading
          if (!$.contains(document, this)) return;

          var cm = CodeMirror.fromTextArea(this, {
            lineNumbers: true,
            lineWrapping: true,
            mode: $(this).attr('data-code-editor-type') || 'yaml',
            readOnly: $(this).attr('data-read-only') === 'true'
          });
          cm.setSize('100%', '20vh');
          this.CodeMirror = cm;
          $(this).addClass('code-editor-formatted');
          cm.refresh();
        });
      })
      .fail(function () {
        // The textareas remain usable as plain text areas
        console.warn('CodeMirror failed to load for report code editor fields');
      });
  },

  // Load the CodeMirror bundle and stylesheet once, sharing the request between edit forms. $.ajax is used with
  // cache, as in retrieve_requested_handlebars_templates, since $.getScript disables caching.
  load_codemirror: function (js_url, css_url) {
    if (typeof CodeMirror !== 'undefined') return $.Deferred().resolve().promise();

    if (!$(`link[href="${css_url}"]`).length) {
      $('head').append($('<link rel="stylesheet">').attr('href', css_url));
    }

    var request = _fpa.status.codemirror_load || $.ajax({ url: js_url, dataType: 'script', cache: true });
    _fpa.status.codemirror_load = request;
    request.fail(function () { _fpa.status.codemirror_load = null; });
    return request;
  },

  reports_result: function (block, data) {
    _fpa.postprocessors_reports.setup_clean_sql(block);
    // Read-only YAML result editors need CodeMirror, which is loaded on demand the first time a result is shown
    _fpa.postprocessors_reports.setup_code_editors(block);
    block.removeClass('use-secure-view-on-links-setup');
    _fpa.form_utils.setup_secure_view_links(block);
    if (data) {
      // Update the search form results count bar manually
      var c = block.find('.result-count').html();
      var table_count = block.find('.count-only td[data-col-type="result_count"]').not('.report-el-was-from-new');
      if (table_count.length === 1) {
        c = table_count.html();
      }
      c = parseInt(c);
      data.count = { count: c, show_count: c };

      // The admin layout loads this template asynchronously, so it may not be registered yet
      var show_count = function (attempts_left) {
        if (_fpa.templates['search-count-template']) {
          $('[data-report-count]').html(_fpa.templates['search-count-template'](data));
        }
        else if (attempts_left > 0) {
          window.setTimeout(function () { show_count(attempts_left - 1); }, 100);
        }
      };
      show_count(50);
    }


    window.setTimeout(function () {

      var by_auto_search_btn = $('#report-form-auto-submitter-btn');
      var by_auto_search = (by_auto_search_btn.attr('data-submitted') == 'true');
      by_auto_search_btn.attr('data-submitted', null);

      var report_type_results = block.is('.report-results-block.report-type-report')
        ? block
        : block.find('.report-results-block.report-type-report').first();
      var is_report_type_result = report_type_results.length > 0;
      var report_type_forms = $();
      var by_report_type_auto_submit = false;
      if (is_report_type_result) {
        var report_type_id = report_type_results.closest('.report-container').attr('data-report-id');
        report_type_forms = $('form.search_report[data-report-type="report"]');
        if (report_type_id) {
          report_type_forms = report_type_forms.filter(function () {
            return $(this).attr('data-report-id') === report_type_id;
          });
        }
        by_report_type_auto_submit = report_type_forms.first().attr('data-auto-submit') === 'true';
        report_type_forms.attr('data-auto-submit', 'false');
      }

      var table_cell_types = _fpa.postprocessors_reports.table_cell_types;
      if (is_report_type_result) {
        if (by_report_type_auto_submit) {
          var control_position = report_type_forms.first().attr('data-report-control-position') || 'go-to-results';
          _fpa.reports.report_position_buttons(control_position, false);
        }
        else if (!report_type_results.hasClass('no_results_scroll') && block.find('.count-only').length === 0) {
          if (data.count && parseInt(data.count.count, 10) === 0) {
            _fpa.reports.report_position_buttons('go-to-form');
          }
          else {
            $('.postprocessed-scroll-here').removeClass('postprocessed-scroll-here').addClass('prevent-scroll');
            _fpa.reports.report_position_buttons('go-to-results');
          }
        }
      }
      else if (data.count && data.count.count != 0 && !by_auto_search) {
        $('.postprocessed-scroll-here').removeClass('postprocessed-scroll-here').addClass('prevent-scroll');
        _fpa.reports.report_position_buttons('go-to-results');
      }
      else {
        _fpa.reports.report_position_buttons('go-to-form');
        if (!by_auto_search) return;
      }

      block.find('td a.edit-entity').click(function () {
        block.find('.item-selected').removeClass('item-selected');
        block.find(this).parents('tr').first().addClass('item-selected');
      });
      block.find('td[data-col-type="master_id"]').on('click', function () {
        window.open(_fpa.app_paths.app_path('/masters/' + $(this).html().trim()), "_blank");
        block.find('.item-selected').removeClass('item-selected');
        $(this).addClass('item-selected');
      }).addClass('hover-link');

      for (var i in _fpa.state.alternative_id_fields) {
        var field = _fpa.state.alternative_id_fields[i];

        block.find('td[data-col-type="' + field + '"]').on('click', function () {
          window.open(_fpa.app_paths.app_path('/masters/' + $(this).html().trim() + '?type=' + $(this).attr('data-col-type')), "_blank");
          block.find('.item-selected').removeClass('item-selected');
          block.find(this).addClass('item-selected');
        }).addClass('hover-link');
      }

      for (let t in table_cell_types) {
        if (table_cell_types.hasOwnProperty(t)) {
          const table = table_cell_types[t];

          if (block.find('td[data-col-table="' + t + '"]').length > 0) {
            for (let i in table) {

              if (table.hasOwnProperty(i)) {

                const idname = table[i];
                _fpa.cache.get_definition(i, function () {
                  const pe = _fpa.cache.fetch(i);
                  const cells = block.find('td[data-col-table="' + t + '"][data-col-type="' + idname + '"]');
                  cells.each(function () {
                    var cell = $(this);
                    var d = cell.html();
                    var p = _fpa.get_item_by('value', pe, d);

                    if (!p || p.value == null) {
                      p = _fpa.get_item_by('id', pe, d);
                    }
                    if (p) cell.append(' <em>' + p.name + '</em>');
                  });
                });
              }
            }
          }
        }
      }
      _fpa.reports.results_subsearch(block);
      _fpa.reports.results_perform_action_link(block);
      _fpa.reports.results_select_items_for_form(block);
      _fpa.reports_tree.show_table_as_tree(block.find('.report-results-table-block table.tree-table'));
      _fpa.form_utils.setup_tablesorter(block.find('.report-results-table-block'));
      block.find('.expandable').not('.attached-exp').on('click', function () {
        if ($(this).attr('disabled')) return;
        _fpa.form_utils.toggle_expandable($(this));
      }).addClass('attached-exp');
      $('prevent-scroll').removeClass('prevent-scroll');
      // Allow special handling when reports load 
      _fpa.reports.custom_results_handling(block, data);
    }, 50);

    window.setTimeout(function () {
      _fpa.postprocessors_reports.report_format_result_cells(block, data);
    }, 500);

  },

  report_format_result_cells: function (block, data) {
    $('td[data-col-type$="_when"], td[data-col-type$=" when"], td[data-col-type$="_date"], td[data-col-type$=" date"], td[data-col-type="date"], td[data-col-var-type="Date"], [data-col-var-type="Date"] rldata').not('.td-date-formatted, [data-col-var-type="Time"]').each(function () {
      var d = null;
      var val = $(this).html();
      if (val == 'Invalid DateTime')
        d = '';
      else if (!_fpa.utils.is_blank(val))
        d = _fpa.utils.YMDtoLocale(val);
      $(this).html(d);
    }).addClass('td-date-formatted');

    $('td[data-col-var-type="Time"], [data-col-var-type="Time"] rldata').not('.td-time-formatted').each(function () {
      var d = null;
      var val = $(this).html();
      if (val === 'Invalid DateTime')
        d = '';
      else if (!_fpa.utils.is_blank(val))
        d = _fpa.utils.YMDtimeToLocale(val);
      $(this).html(d);
    }).addClass('td-time-formatted');

    $('td[data-col-type$="_at"], td[data-col-type$="_time"], td[data-col-type$=" time"], td[data-col-type$=" at"]').not('.td-time-formatted').each(function () {
      var d = null;
      var val = $(this).html();
      if (val == 'Invalid DateTime')
        d = '';
      else if (val && val != '')
        d = _fpa.utils.YMDtimeToLocale(val);
      if (d && d.split(' ').length > 1) d = d.split(' ').slice(1).join(' ')
      $(this).html(d);
    }).addClass('td-time-formatted');

    $('td[data-col-var-type="TrueClass"],td[data-col-var-type="FalseClass"]').each(function () {
      var res = $(this).html();
      if (res == 'true')
        $(this).html('<div><div class="report-cb-inner"><span class="glyphicon glyphicon-check report-val-checked"></span></div></div>')
      else if (res == 'false' || !res)
        $(this).html('<div><div class="report-cb-inner"><span class="glyphicon glyphicon-unchecked report-val-unchecked"></span></div></div>')
    })


  },

  // Edit and New forms need some additional help, since we are attempting to push a form into a table row, which
  // is not valid HTML markup. Instead, we need to make use of the 'form' attribute on input, select and textarea elements,
  // which point the entry back to a form block that sits outside of the table.
  handle_report_edit_form: function (block, data) {


    var form = block.find('form');
    var form_id = form.attr('id');
    var row = block.find('tr');
    var item_id = form.attr('data-object-id');

    // if there is an item_id then we are editing a current row.
    // otherwise we are adding a new item
    if (item_id) {
      var orig_row = $('tr#report-item-' + item_id);
    }
    else {
      var orig_row = $('tr#report-item-new');
    }
    orig_row.after(row);
    orig_row.hide();

    // There are typically some hidden fields in the form that need to be moved in with the table fields
    var hidden = block.find('input');
    row.find('.report-edit-btn-cell').append(hidden);

    // Add the form attribute to the fields, pointing to the id of the form
    row.find('input, select, textarea, button').each(function () {
      $(this).attr('form', form_id);
    });

    // Format the block to ensure dates and masked fields, etc work as expected
    _fpa.form_utils.format_block(row);

    _fpa.utils.scrollTo(row, 200, -50);
    // Setup the cancel button
    row.find('#report-edit-cancel').click(function (ev) {
      ev.preventDefault();
      orig_row.show();
      row.remove();
      block.html('');
    });
  },


  report_edit_form: function (block, data) {

    // Copy the cells that aren't in the edit fields set
    window.setTimeout(function () {

      const $edit_row = $('tr.report-item-edit');

      // $edit_row.find('td').not('.report-edit-btn-cell').addClass('report-el-edit-cell');

      $('tr.item-selected td').not('.report-edit-btn-cell, .report-el-object-id, .attached_report_search').each(function () {
        const $this = $(this);
        const dct = $this.attr('data-col-type').replaceAll(/[^a-zA-Z0-9\-_]/g, '_');
        const $edit_cell = $(`td.report-el-edit-${dct}`);
        if ($edit_cell.length) return;

        const $newel = $this.clone();

        var $replace_cell = $edit_row.find(`td.report-el-edit-disabled-cell-${dct}`)
        $replace_cell.replaceWith($newel);

        // If the field contains a canvas element, make sure it is set up
        const $canvas = $newel.find('canvas');
        if ($canvas.length === 0) return;

        const origcanvas = $this.find('canvas')[0];
        $canvas[0].getContext('2d').drawImage(origcanvas, 0, 0);
      })

      _fpa.postprocessors.handle_report_edit_form(block, data);
      _fpa.postprocessors_reports.setup_code_editors($edit_row);
    }, 10)
  },

  // Replaces the cells of an edited row (or adds the saved row for a new item) with the values from the server. Cells
  // listed in cell_html are inserted as the server rendered them (YAML editors and checkboxes); other cells are shown as
  // escaped text or with their show_as. The YAML editors are set up once the row is shown.
  edit_report_result: function (block, data) {
    $('#report-edit-').html("");
    var id = data.report_item.id;
    var row = $('#report-item-' + id);
    // Names of the json/jsonb columns, sent by the server with the saved item
    var json_fields = data.json_fields || [];
    // HTML for cells that the server renders as YAML or checkboxes, keyed by column name
    var cell_html = data.cell_html || {};

    const mapping = {
      'div': 'div',
      'fixed-pre': 'pre',
      'checkbox': 'div',
      'options': 'div',
      'list': 'ul',
      'tags': 'div',
      'choice_label': 'div',
      'iframe': 'div',
      'filestore_view': 'span'
    }


    // if we got a row, then we are simply replacing the data of an existing row based on an edit
    // otherwise we were adding a new item, and a row does not exist yet.
    if (row.length == 0) {
      var row = $('#report-item-new');
      row = row.after(row.clone());
      var newid = data.report_item['id'];
      row.attr('id', 'report-item-' + newid);
      var a = row.find('a.edit-entity');
      var href = a.attr('href');
      a.attr('href', href.replace('new', newid));
      row.find('.report-new-item-btn').remove();
      id = '';
    }

    var show_as = {};
    $('.table-header[data-col-show-as]').not('[data-col-show-as=""]').each(function () {
      const sa = $(this).attr('data-col-show-as');
      const name = $(this).attr('data-col-name');
      show_as[name] = sa;
    })

    for (var i in data.report_item) {
      if (data.report_item.hasOwnProperty(i)) {
        var cell = row.find('[data-col-type="' + i + '"]').first();

        // Cells shown as YAML or checkboxes are rendered by the server, the same way as the results table
        if (cell_html[i] !== undefined) {
          cell.html(cell_html[i]);
          continue;
        }

        var cell_content = data.report_item[i];

        // Values are inserted as text. json/jsonb values are shown as JSON text, as report results show them, and
        // other values are escaped before they are placed in the cell's HTML. Null values are left as they are.
        var is_json = json_fields.indexOf(i) !== -1;
        var escape_value = function (value) {
          return (value === null || value === undefined) ? value : _fpa.utils.escape_html(value);
        };

        // Show as a specific type
        var ct = cell.attr('data-col-type');
        var sa = show_as[ct];

        // Format the cell as a list if it is an array or show_as specifies it is tags. JSON values are not lists here.
        var is_array = cell.attr('data-col-var-type') === 'Array';
        var is_tags = show_as[i] == 'tags';
        if (!is_json && cell_content && (is_array || is_tags)) {
          var ul_class = is_tags ? 'report-result-cell-tags' : 'report-list-items'
          var $res = $(`<ul class="${ul_class}"></ul>`)
          cell_content.forEach((item) => {
            if (!item || item == '') return;

            $res.append($('<li>').addClass(ul_class).text(item));
          })

          cell.html($res);
          continue;
        }

        if (is_json) {
          if (cell_content !== null && cell_content !== undefined) {
            cell_content = escape_value(JSON.stringify(cell_content));
          }
        } else {
          cell_content = escape_value(cell_content);
        }

        if (sa) {
          if (sa === 'filestore_view') {
            cell_content = `<span class="use-secure-view-on-links">${cell_content}</span>`;
          } else {
            sa = mapping[sa] || sa
            cell_content = `<${sa}>${cell_content}</${sa}>`
          }
        }

        cell.html(cell_content);
      }
    };

    row.show();

    $('tr#report-item-edit-' + id).remove();
    $('tr#report-item-new').show();

    window.setTimeout(function () {
      row.find('.td-time-formatted').removeClass('td-time-formatted');
      row.find('.td-date-formatted').removeClass('td-date-formatted');
      _fpa.postprocessors_reports.report_format_result_cells(row, data);
      // The new row's cells are hidden until the class is removed, so CodeMirror must be set up once they are shown
      row.find('td').removeClass('report-el-was-from-new');
      _fpa.postprocessors_reports.setup_code_editors(row);
      row.removeClass('use-secure-view-on-links-setup');
      _fpa.form_utils.setup_secure_view_links(row);
    }, 50)

  },

  master_search_results: function (block, data) {
    $('#master_results_block').attr('data-report-res-name', data.report_res_name);
  }

};
$.extend(_fpa.postprocessors, _fpa.postprocessors_reports);
$.extend(_fpa.preprocessors, _fpa.preprocessors_reports);

// Editors in a section that was hidden when rendered (such as master record details) are set up when it is opened.
// Editors that were set up while hidden do not show their text until refreshed, so refresh those when it is opened.
$(document).on('shown.bs.collapse', function (e) {
  _fpa.postprocessors_reports.setup_code_editors($(e.target), true);
  $(e.target).find('textarea.code-editor-formatted').each(function () {
    if (this.CodeMirror) this.CodeMirror.refresh();
  });
});

// The caret of an expandable read-only YAML field points down while its section is open
$(document).on('shown.bs.collapse hidden.bs.collapse', '.report-yaml__collapse', function (e) {
  var open = e.type === 'shown';
  $(`[data-target="#${this.id}"]`).toggleClass('glyphicon-triangle-bottom', open).toggleClass('glyphicon-triangle-right', !open);
});

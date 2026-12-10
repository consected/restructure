_fpa.form_utils = {
  // Although it would be appropriate to make a real object out of these functions,
  // convenience calling them individually on an ad-hoc basis around the code base does
  // not make this a good choice.

  /**
   * Serialize checked values into a JSON hidden field.
   * @param {jQuery|Element} form Form containing the checkboxes.
   * @param {string} checkbox_selector Selector for checked checkboxes.
   * @param {string} field_name Name of the hidden JSON field.
   * @param {boolean} restore_checkbox_names Whether to restore checkbox names asynchronously.
   * @returns {boolean} Whether all checked values could be serialized.
   */
  set_json_array_param: function (form, checkbox_selector, field_name, restore_checkbox_names) {
    var $form = $(form);
    $form.find('input[type="hidden"]').filter(function () {
      return $(this).attr('name') === field_name;
    }).remove();

    var $checked = $form.find(checkbox_selector).filter(':checked:not(:disabled)');
    var values = [];
    var invalid_value = false;

    $checked.each(function () {
      try {
        values.push(JSON.parse($(this).val()));
      } catch (error) {
        invalid_value = true;
        return false;
      }
    });

    if (invalid_value) return false;

    $form.append($('<input>', {
      type: 'hidden',
      name: field_name,
      value: JSON.stringify(values)
    }));

    if (restore_checkbox_names) {
      var original_names = [];
      $checked.each(function () {
        var $checkbox = $(this);
        var name = $checkbox.attr('name');
        if (name !== undefined) original_names.push({ checkbox: this, name: name });
      }).removeAttr('name');

      window.setTimeout(function () {
        original_names.forEach(function (item) {
          $(item.checkbox).attr('name', item.name);
        });
      }, 0);
    }

    return true;
  },

  set_field_errors: function (block, obj) {
    const invalid_error_prefix = 'invalid_error_message: ';
    if (!obj) {
      // clear previous results
      $('.has-error')
        .each(function () {
          $(this).find('.error-help').remove();
        })
        .removeClass('has-error');
      return;
    }

    var first_field;
    for (var p in obj) {
      if (obj.hasOwnProperty(p)) {
        var v = obj[p];
        var p_underscore = p.underscore();
        var $field = block.find(`[data-attr-name="${p_underscore}"]`).parent().filter(':visible');

        // In certain cases there may be more than one matching item (such as for radio buttons)
        // If so, try to jump to the main .list-group-item container
        if ($field.length > 1) {
          $field = $field.parents('.list-group-item').first();
          if (!first_field) first_field = $field;
        }
        if ($field.length == 1) {
          if (!first_field) first_field = $field;
          $field.addClass('has-error');
          var fn = p.replace(/_/g, ' ');
          //if ($field.hasClass('showed-caption-before')) 
          // Simplify error messages, since field names are often meaningless
          // even if not using captions
          fn = 'Entry';

          if (v.join) v = v.join('; ')

          if (v.indexOf(invalid_error_prefix) >= 0) {
            v = v.replaceAll(invalid_error_prefix, '');
          }
          else {
            fn = fn || '';
            v = fn + ' ' + v;
          }
          var el = $(`<p class="help-block error-help error-for-${p_underscore}" data-error-key="${p_underscore}">${v}</p>`);
          $field.append(el);
          delete obj[p];
          obj.Form = 'has errors. Check the highlighted fields.';
        }
      }
    }
    if (first_field) _fpa.utils.jump_to_linked_item(first_field, -300);
  },

  clear_content: function (block) {
    block.removeClass('in');
    block.html('');
  },

  toggle_expandable: function (block) {
    if (block.hasClass('expanded')) block.removeClass('expanded');
    else block.addClass('expanded');
  },

  highlight_tracker_history_item: function (block, data) {
    data = _fpa.utils.get_data_attribs($(block));
    window.setTimeout(function () {
      $(data.tracker_history_item).addClass('item-highlight');
    }, 1000);
  },

  toggle_on_click_call: function (block, fn_name) {
    if (!fn_name) fn_name = block.attr('data-on-click-call');

    var els = fn_name.split('.');

    var fn = _fpa[els[0]][els[1]];

    if (fn_name && fn) {
      var attrs = _fpa.utils.get_data_attribs(block);

      fn(block, attrs);
    } else {
      console.log('no data-on-click-call value or function set');
    }
  },

  toggle_on_click_show: function (block) {
    var strdata = block.attr('data-on-click-show');

    var items = strdata.split(',');

    var attrs = _fpa.utils.get_data_attribs(block);

    for (var item, i = 0; (item = items[i]); i++) {
      item = item.trim();
      var name_target = item.split('@');
      block = $(name_target[1]);

      if (block.length == 0)
        console.log('the target provided to toggle_on_click_show does not exist: ' + name_target[1]);
      _fpa.view_template(block, name_target[0], attrs);
    }
  },

  on_open_click: function (block, timeout) {
    var res = block
      .find('.on-open-click a[data-remote="true"], .on-open-click a[data-target]')
      .not('.auto-clicked')
      .addClass('auto-clicked prevent-autoclick-scroll');
    res.each(function () {
      var item = $(this);

      if (item.hasClass('was-autoclicked')) return;
      item.addClass('was-autoclicked');

      var p = timeout;
      if (!p) {
        p = item.attr('data-open-priority');
        if (!p) p = 20;
        else p = parseInt(p);
      }

      window.setTimeout(function () {
        // item.trigger('click.rails');
        item.click();
      }, p);
    });
  },

  // Called on form submit event for AJAX or page submissions, to ensure
  // all fields are appropriately handled
  // In report edit forms, the input fields are outside the DOM block, but refer to the
  // form using the "form" attribute, indicating they belong to it. Check for this
  // and adjust the block to be formatted appropriately.
  on_form_submit: function (block) {
    var form_block = block;

    if (block && block.is('form')) {
      var form_id = block.prop('id');
      if (form_id) {
        var inputs = $(`[form="${form_id}"]`).parent();
        if (inputs.length) {
          block = inputs;
        }
      }
    }

    // Synchronize CodeMirror editors to their backing textareas before submission
    _fpa.form_utils.save_codemirror_editors(form_block);
    if (block !== form_block) {
      _fpa.form_utils.save_codemirror_editors(block);
    }

    _fpa.form_utils.date_inputs_to_iso(block);
    _fpa.form_utils.unmask_inputs(block);
  },

  // Save all CodeMirror editor instances within a block back to their backing textareas.
  // Safely skips elements where CodeMirror was never initialized.
  save_codemirror_editors: function (block) {
    block.find('.code-editor').each(function () {
      if (this.CodeMirror) {
        this.CodeMirror.save();
      }
    });
  },

  unmask_inputs: function (block) {
    var inputs = block.find("input[data-unmask='number'].is-masked");
    inputs
      .each(function () {
        var res = $(this).cleanVal();
        if (res) {
          $(this).val(res);
        }
      })
      .removeClass('is-masked');
  },

  date_inputs_to_iso: function (block) {
    var dates = block.find('input.date-is-local');
    if (dates.length > 0) {
      dates
        .each(function () {
          var v = $(this).val();
          if (v || v !== '') {
            var res = _fpa.form_utils.locale_date_to_iso(v);
            if (res) {
              $(this).val(res);
            }
          }
        })
        .removeClass('date-is-local');
    }
  },

  locale_date_to_iso(v) {
    if (!v) return;

    return _fpa.utils.parseLocaleDate(v).asYMD();
  },

  locale_datetime_to_iso(v) {
    if (!v) return;

    return _fpa.utils.parseLocaleDateTime(v).toISOString();
  },

  // Handle big-select fields
  setup_big_select_fields(block) {
    // First, process any JSON data elements that store big-select configuration
    // This approach avoids inline script tags that fail CSP when loaded via AJAX
    block.find('script.big-select-data[type="application/json"]').each(function () {
      var $dataEl = $(this);
      var fieldId = $dataEl.data('field-id');
      var optionsAttr = $dataEl.attr('data-options');
      var hashAttr = $dataEl.attr('data-hash');

      // Parse JSON from attributes (jQuery .data() may not parse HTML-escaped JSON correctly)
      var options = {};
      var hashData = {};
      try {
        if (optionsAttr) options = JSON.parse(optionsAttr);
      } catch (e) {
        // Ignore parse errors - field will work without options
      }
      try {
        if (hashAttr) hashData = JSON.parse(hashAttr);
      } catch (e) {
        // Ignore parse errors - field will be skipped if no hash data
      }

      var field = document.getElementById(fieldId);
      if (field) {
        field.big_select_options = field.big_select_options || options;
        field.big_select_hash = field.big_select_hash || {};
        // Merge in the hash data (which contains subtype -> data mapping)
        Object.assign(field.big_select_hash, hashData);
      }
      // Remove the data element after processing
      $dataEl.remove();
    });

    block
      .find('.use-big-select')
      .not('.big-select-su')
      .each(function () {
        var label = '';
        var hash = $(this)[0].big_select_hash;
        var opts = $(this)[0].big_select_options;
        // Skip this field if no data available
        if (!hash || Object.keys(hash).length === 0) {
          return;
        }
        $.big_select(
          $(this),
          $('#primary-modal .modal-body'),
          hash,
          function () {
            _fpa.show_modal('', label);
          },
          function () {
            _fpa.hide_modal();
          },
          opts
        );
      })
      .addClass('big-select-su');
  },

  setup_select_filtering(block) {
    block
      .find('[data-select-filtering-target]')
      .not('.done-select-filtering')
      .each(function () {
        var sf = $(this).attr('data-select-filtering-target');
        var don = $(this).attr('data-object-name');
        var fn = don && don.replace('__', '_');
        var curr_el = $(this);
        var val = curr_el.val();

        // Store the target field name for use in change handler
        // The change handler will look for the target element dynamically
        var target_field_name = sf;
        var standard_id_selector = sf[0] === '#' ? sf : `#${fn}_${sf}`;

        // Initial call - try to find and update the target
        _fpa.form_utils.select_filtering_changed(val, target_field_name, standard_id_selector);

        curr_el.on('change', function () {
          var newVal = $(this).val();
          _fpa.form_utils.select_filtering_changed(newVal, target_field_name, standard_id_selector);
        });
      })
      .addClass('done-select-filtering');
  },
  setup_select_as_radio_buttons(block) {
    const $els = block.find('select.as-radio-buttons').not('.attached-radio-buttons');
    $els.each(function () {
      // Get the select element
      var uid = Math.random().toString().id_underscore();
      var $selectElement = $(this);
      var name = $selectElement.attr('name');
      var sel_id = `${$selectElement.attr('id')}--${uid}`;
      var attr_name = $(this).attr('data-attr-name');
      var object_name = $(this).attr('data-object-name');

      // Get the options from the select element
      var $options = $selectElement.find('option');

      // Create a container for the radio buttons
      var $radioContainer = $(`<div class="select-as-radio-buttons button-radio" id="${sel_id}"></div>`);

      // Iterate over the options and create radio buttons
      $options.each(function () {
        var value = $(this).attr('value');
        var text = $(this).html();
        if (!text || text == '') text = '(not set)'
        var id = `${sel_id}_${value.id_underscore()}`;
        var checked = $(this).is(':selected') ? 'checked' : '';
        var data = `data-attr-name="${attr_name}" data-object-name="${object_name}"`;
        // Create a radio button and label
        var $radio = $(`<div class="sarb-item"><input ${checked} ${data} type="radio" name="${name}" id="${id}" value="${value}"/><label for="${id}" class="radio-label">${text}</label></div>`);

        // Append the radio button and label to the container
        $radioContainer.append($radio);
      });

      // Replace the select element with the radio buttons
      $selectElement.replaceWith($radioContainer);
    }).addClass('attached-radio-buttons');

    if ($els.length) {
      // If any radio buttons replaced select fields, initialize them to trigger show_if items
      // Don't pass form_data, since the initial value will be used in the on "change" function,
      // which won't reflect field changes made by the user subsequently.
      _fpa.form_utils.init_edit_form_show_if_triggers(block);
    }
  },

  // Setup change triggers on form fields to handle show_if conditions in edit forms
  // This previously accepted form_data, but the closure held the initial value of the form fields
  // causing incorrect behaviour. Now form_data is initialized from the form fields on each change event.
  init_edit_form_show_if_triggers: function (block) {
    const form_els = block.find('[data-attr-name][data-object-name]').not('.attached-show-if-triggers');
    form_els.on('change click keyup', function () {
      const $el = $(this);
      const obj_name = $el.attr('data-object-name');
      const a_name = $el.attr('data-attr-name');
      // Initialize form_data from the form fields.
      var form_data = _fpa.form_utils.data_from_form(block);
      if (a_name != 'e_signed_how' && form_data[obj_name]) {
        if ($el.attr('type') == 'checkbox') {
          form_data[obj_name][a_name] = $el.is(':checked');
        } else {
          form_data[obj_name][a_name] = $el.val();
        }
        form_data[obj_name].current_mode = 'edit';
        _fpa.show_if.methods.show_items(block, form_data[obj_name]);
      }
    }).addClass('attached-show-if-triggers');
  },

  select_filtering_changed(val, target_field_name, standard_id_selector) {
    // Try to find the target element - first by big-select data-attr-name, then by standard ID
    // Supports backward compatibility: when called with only 2 args (from report_criteria.js),
    // the second arg is a CSS selector, not a field name.
    var $target;

    // If no standard_id_selector provided, treat target_field_name as the selector (backward compat)
    if (!standard_id_selector) {
      standard_id_selector = target_field_name;
      target_field_name = null;
    }

    // First try to find a big-select input with matching data-attr-name
    if (target_field_name && target_field_name[0] !== '#' && target_field_name[0] !== '[') {
      $target = $(`input.use-big-select[data-attr-name="${target_field_name}"]`);
    }

    // If not found, fall back to standard ID/CSS selector
    if (!$target || $target.length === 0) {
      $target = $(standard_id_selector);
    }

    if ($target.length === 0) {
      return;
    }

    // Set the subtype attribute for big-select filtering
    $target.attr('data-big-select-subtype', val);

    // Also handle optgroup filtering for regular select elements
    $(`${standard_id_selector} optgroup[label]`).hide().attr('disabled', 'disabled');
    // Case insensitive filtering
    $(`${standard_id_selector} optgroup[label="${val}" i]`).show().attr('disabled', null);
    if ($target.hasClass('attached-chosen')) {
      // Refresh the associate chosen.js values if chosen is attached to this field
      $target.trigger('chosen:updated');
    }
  },

  data_from_form: function (block) {
    var form_els = block.find('[data-attr-name][data-object-name]');
    var form_data = {};
    var in_option = null;
    form_els.each(function () {
      var e = $(this);
      var obj_name = e.attr('data-object-name');
      var a_name = e.attr('data-attr-name');

      if (a_name == 'option_type') {
        in_option = e.val();
        if (in_option && in_option != '') var full_option_type = obj_name + '_' + in_option;
        else full_option_type = null;
      }

      if (!form_data[obj_name]) {
        form_data[obj_name] = { item_type: obj_name };
        form_data[obj_name].full_option_type = full_option_type;
      }
      // An embedded form's fields carry the embedded definition's own version, unrelated to the outer form
      var own_vdef_version = e.attr('data-vdef-version');
      if (own_vdef_version) {
        form_data[obj_name].vdef_version = own_vdef_version;
        form_data[obj_name].embedded_form = true;
      }
      if (e[0] && e[0].type == 'radio') {
        if (e.is(':checked')) form_data[obj_name][a_name] = e.val();
      } else if (e[0] && e[0].type == 'checkbox') {
        if (e.is(':checked')) form_data[obj_name][a_name] = true;
      } else {
        form_data[obj_name][a_name] = e.val();
      }
    });

    var obj_id = block.find('[data-item-id]').attr('data-item-id');
    for (var fo in form_data) {
      if (form_data.hasOwnProperty(fo)) if (!form_data[fo].id) form_data[fo].id = obj_id;
    }

    return form_data;
  },


  handle_sub_list_filters: function ($control, init) {
    var $a = $control;
    var sl = $a.attr('data-filter-sub-list');
    var attr = $a.attr('data-filter-sub-list-attr');
    var val = $a.attr('data-filter-val');
    var $targets = $('[data-sub-list="' + sl + '"] [data-sub-item][data-' + attr + '="' + val + '"]');

    if (!init) {
      var filter_out = $a.hasClass('active');
      if (filter_out) {
        $a.removeClass('active');
      } else {
        $a.addClass('active');
      }
    }

    filter_out = !$a.hasClass('active');

    if (filter_out) {
      $targets
        .slideUp(function () {
          _fpa.form_utils.format_block($(this));
        })
        .addClass('filtered-out');
    } else {
      $targets
        .slideDown(function () {
          _fpa.form_utils.format_block($(this));
        })
        .removeClass('filtered-out');
    }
  },

  handle_sub_list_order: function ($control, init) {
    var $a = $control;
    var sl = $a.attr('data-order-sub-list');
    var val = $a.attr('data-order-val');

    var $targets = $('[data-sub-list="' + sl + '"]');

    if (!init) {
      var order_alt = $a.hasClass('active');
      if (order_alt) {
        $a.removeClass('active');
      } else {
        $a.addClass('active');
      }
    }

    order_alt = $a.hasClass('active');

    _fpa.form_utils.sort_blocks($targets, order_alt);
  },

  handle_sub_list_expander: function ($control, init) {
    var $a = $control;
    var sl = $a.attr('data-expander-sub-list');
    var $targets = $('[data-sub-list="' + sl + '"]');

    if (!init) {
      var expander_alt = $a.hasClass('active');
      if (expander_alt) {
        $a.removeClass('active');
        // Shrink and make expandable
        $targets.find('.list-group').addClass('expandable expandable-target').attr('data-toggle', 'expandable');

      } else {
        // Expand and remove expandable
        $a.addClass('active');
        $targets.find('.list-group').removeClass('expandable expandable-target').attr('data-toggle', null);
      }
    }

    expander_alt = $a.hasClass('active');
    _fpa.form_utils.setup_data_toggles($targets.parent())
    _fpa.form_utils.format_block($targets.parent());
  },

  handle_sub_list_layout: function ($control, init) {
    var $a = $control;
    var sl = $a.attr('data-layout-sub-list');
    var val = $a.attr('data-force-layout');
    var $targets = $('[data-sub-list="' + sl + '"] .common-template-item, [data-sub-list="' + sl + '"] .new-block');

    if (!init) {
      var layout_alt = $a.hasClass('active');
      if (layout_alt) {
        return;
      } else {
        $('[data-layout-sub-list="' + sl + '"][data-force-layout]').removeClass('active');
        $a.addClass('active');
      }
    }

    if (val == 'wide-block') {
      $targets.removeClass('card-block').addClass('wide-block');
      $targets.find('.list-group').addClass('expandable').attr('data-toggle', 'expandable');
    } else {
      $targets.addClass('card-block').removeClass('wide-block');
      $targets.find('.list-group').removeClass('expandable').attr('data-toggle', null);
    }
    _fpa.form_utils.format_block($targets.parents('[data-sub-list="' + sl + '"]').parent());
  },

  // Setup the typeahead prediction for a specific text input element
  setup_typeahead: function (element, list, name, limit, options) {
    if (typeof list === 'string') list = _fpa.cache.fetch(list);

    var hasObjectItems = list && list.length && typeof list[0] === 'object';

    var items = new Bloodhound({
      datumTokenizer: hasObjectItems
        ? function (datum) {
          return Bloodhound.tokenizers.whitespace(datum.label || '');
        }
        : Bloodhound.tokenizers.whitespace,
      queryTokenizer: Bloodhound.tokenizers.whitespace,
      local: list,
    });

    var def = {
      hint: true,
      highlight: true,
      minLength: 1,
      autoselect: true,
    };

    if (!options) options = {};

    for (var i in def) {
      if (def.hasOwnProperty(i)) {
        if (!(i in options)) {
          options[i] = def[i];
        }
      }
    }

    var dataset = {
      name: name,
      source: items,
    };

    if (hasObjectItems) {
      dataset.display = function (item) {
        return item.label;
      };
    }

    if (limit) {
      dataset.limit = limit;
    }

    $(element)
      .typeahead(options, dataset)
      .on('typeahead:select typeahead:autocomplete', function (_ev, suggestion) {
        if (suggestion && typeof suggestion === 'object') {
          $(this).attr('data-creatable-selected-label', suggestion.label);
          $(this).attr('data-creatable-selected-value', suggestion.value);
          $(this).val(suggestion.label);
        }
      })
      .on('input', function () {
        var selectedLabel = $(this).attr('data-creatable-selected-label');
        if (selectedLabel && $(this).val() !== selectedLabel) {
          $(this).removeAttr('data-creatable-selected-label');
          $(this).removeAttr('data-creatable-selected-value');
        }
      })
      .on('keypress', function (ev) {
        if (ev.keyCode != 13) return;
        var dnf = $(this).attr('data-next-field');
        if (dnf) $(dnf).focus();
        var v = $(this).val();
        if (v && v != '') $(this).addClass('has-value');
      });
  },

  // Make subtitutions in moustaches, when in view mode.
  // This function is called by a handlebars helper rather than in the postprocessor loop
  caption_before_substitutions: function (block, data) {

    block
      .find('.caption-before')
      .not('.cb_subs_done')
      .each(function () {
        const text = $(this).html();
        const new_text = _fpa.substitution.substitute(text, data)
        $(this).html(new_text);
      })
      .addClass('cb_subs_done');


    // Remove empty placeholder captions, even if they have just a blank paragraph
    block
      .find('.placeholder-caption-before')
      .not('.phcb_subs_done')
      .each(function () {
        var text = $(this).text();
        if (!text) $(this).hide().html(null);
      })
      .addClass('phcb_subs_done');
  },

  // Resize all labels in a block for nice formatting without tables or fixed widths
  resize_labels: function (block, data, force) {
    if (!block) block = $(document);

    var block_list = block.find('.list-group:visible, .view-object[aria-expanded="true"]');
    if (!force) {
      block_list = block_list.not('.attached-resize-labels');
    }
    block_list.each(function () {
      // Cheap optimization to make the UI feel more responsive in large result sets
      var self = $(this);

      if (_fpa.processor_handlers && _fpa.processor_handlers.label_changes) _fpa.processor_handlers.label_changes(self);

      window.setTimeout(function () {
        var wmax = 0;
        // Get all the items that need resizing PLUS the caption-before each, allowing them to be excluded
        var list_items = self
          .find(
            '.list-group-item.result-field-container, .list-group-item.result-notes-container, .list-group-item.edit-field-container, .list-group-item.caption-before'
          )
          .not('.all-fields-caption, .force-no-caption-before');

        var prev_caption_before = false;
        list_items.each(function () {
          var this_caption_before =
            $(this).hasClass('caption-before') && !$(this).hasClass('caption-before-keep-label');
          if (prev_caption_before && !this_caption_before) {
            $(this).find('small, label').not('.radio-label').remove();
          }
          prev_caption_before = this_caption_before;
        });

        var lgi = self
          .find('.list-group-item.result-field-container, .list-group-item.edit-field-container')
          .not(
            '.is-heading, .is-sub-heading, .is-minor-heading, .is-full-width, .is-combo, .record-meta, .edit-form-header, .has-caption-before'
          );

        var all = lgi.find('small, label').not('.radio-label');
        all
          .addClass('label-resizer')
          .css({ whiteSpace: 'nowrap', width: 'auto', minWidth: 'inherit', marginLeft: 'inherit' });

        var block_width = lgi.first().parent().width();

        all.each(function () {
          if ($(this).is(':visible')) {
            var wnew = $(this).width();
            if (wnew > wmax) wmax = wnew;
          }
        });

        if (wmax > block_width * 0.5) wmax = block_width * 0.5;

        if (wmax > 10) {
          if (lgi.parents('form').length === 0) {
            lgi.css({ paddingLeft: wmax + 30 }).addClass('labels-resized');
            all
              .css({ minWidth: wmax, width: wmax, marginLeft: -wmax - 14, whiteSpace: 'normal' })
              .addClass('list-small-label');
          } else {
            all.css({ minWidth: wmax + 6, width: wmax + 6, whiteSpace: 'normal' }).addClass('list-small-label');
          }
        }

        _fpa.form_utils.make_labels_placeholders(block);

        lgi.addClass('done-label-resize');
      }, 1);
      self.addClass('attached-resize-labels');
    });
  },

  make_labels_placeholders: function (block) {
    block
      .find('.make-labels-placeholders')
      .not('.done-labels-placeholders')
      .each(function () {
        $(this)
          .find('.edit-field-container label, .edit-field-container small')
          .not('.radio-label')
          .each(function () {
            var f = $(this).attr('for');
            var el = $(`#${f}`);
            if (!el.length || el.attr('type') == 'radio' || el.attr('type') == 'checkbox') return;
            if (el[0].tagName == 'SELECT') {
              if (el.find('option[selected]').length == 0) {
                var selected = 'selected';
              }
              el.prepend(`<option disabled ${selected} class="select-option-placeholder">${$(this).text()}</option>`);
            } else {
              el.attr('placeholder', $(this).text());
            }
            $(this).hide();
          });
      })
      .addClass('done-labels-placeholders');
  },

  // Indicate items that have been entered on a form, making it visually fast to see
  // when there are many search form inputs
  setup_has_value_inputs: function (block) {
    if (!block) block = $(document);

    var set_has = function (item) {
      if (item.val() != '') item.addClass('has-value');
      else item.removeClass('has-value');
    };

    var items = block.find('input, select').not('.attached-has-value');
    items
      .on('change', function () {
        set_has($(this));
      })
      .each(function () {
        set_has($(this));
      })
      .addClass('attached-has-value');
  },

  // Setup the "chosen" tags on multiple select form elements (also used outside forms for
  // simple view of tags
  setup_chosen: function (block) {
    if (!block) block = $(document);

    var sels = block.find('select[multiple], select.use-chosen, .report-criteria-fields-block select, .use-chosen select').not('.attached-chosen');
    // Place the chosen setup into a timeout, since it is time-consuming for a large number
    // of "tag" fields, and blocks the main thread otherwise.
    sels
      .each(function () {
        var sel = $(this);
        window.setTimeout(function () {
          var no_sel_text = 'no tags selected';
          var alt_nst = sel.attr('data-nothing-selected-text');
          if (alt_nst) no_sel_text = alt_nst;
          sel.chosen({ width: '100%', placeholder_text_multiple: no_sel_text, hide_results_on_select: false, display_disabled_options: false, allow_single_deselect: true });

          sel.on('chosen:showing_dropdown', function (evt, params) {

            window.setTimeout(_fpa.cancel_remote, 50);

            // Access the element
            var $el = params.chosen.container;
            var el = $el[0];
            var style = el.style;
            var bc = el.getBoundingClientRect();

            // Save the original position and sizes
            $el.orig_sizes = {
              width: $el.width(),
              minHeight: $el.height(),
              position: style.position,
              top: style.top,
              left: style.left,
              zIndex: style.zIndex,
            };

            // Set where we want to position the element
            var new_sizes = $.extend({}, $el.orig_sizes);
            new_sizes.position = 'absolute';
            new_sizes.top = bc.top + window.pageYOffset;
            new_sizes.left = bc.left + window.pageXOffset;
            new_sizes.zIndex = 999999;

            // Placeholder to the original position, plus it keeps the correct size for the form
            var $elclone = ($el.elclone = $el.clone());
            $elclone.find('.chosen-drop').remove();
            $el.before($elclone);

            // Set the new position and move the chosen box into the body
            $el.css(new_sizes);
            $('body').append($el);
          });

          sel.on('chosen:hiding_dropdown', function (evt, params) {
            // Move the chosen box back into its form, and remove the placeholder
            var $el = params.chosen.container;
            $el.css($el.orig_sizes);
            $el.elclone.before($el);
            $el.elclone.remove();
          });
        }, 1);
      })
      .addClass('attached-chosen');

    var $dfs = sels.filter('[data-filter-selector], [data-filters-select]');
    _fpa.form_utils.setup_chosen_groups($dfs);
    _fpa.form_utils.setup_form_filtered_select(block);
  },

  setup_chosen_groups: function ($data_filter_selectors) {
    $data_filter_selectors.each(function () {
      var fts = $(this).attr('data-filter-selector')
      const $sel = $(`.attached-chosen[name="search_attrs[${fts}]"]`)
      $sel.on('chosen:showing_dropdown', function (evt, params) {
        // Access the element
        var $chosen = params.chosen.container;
        // Ensure groups are hidden in chosen dropdowns
        console.log('chosen updated');
        var $orig = $(this);
        // Access the element
        // Hide any disabled groups
        var disoptgroups = $orig.find('optgroup[disabled]');
        var $grs = $chosen.find('.group-result')
        $grs.removeClass('group-result-disabled');
        disoptgroups.each(function () {
          const label = $(this).attr('label');
          $grs.filter(`:contains('${label}')`).addClass('group-result-disabled');
        });
      })
    })
  },

  organize_common_templates: function (block) {
    block.find('.common-template-item').each(function () {
      var p = $(this).parents('.common-template-list').first();
      if (p.hasClass('row') && !$(this).hasClass('alt-width')) {
        $(this).addClass('col-md-8 col-lg-6');
      }
    });
  },

  // Call specific view handlers from view_options.view_handlers, which are placed
  // into data-view-handlers markup
  apply_view_handlers: function (block) {
    var bvh = block.find('[data-view-handlers]');
    bvh.each(function () {
      var vh = $(this).attr('data-view-handlers');
      if (vh && _fpa.view_handlers[vh]) _fpa.view_handlers[vh]($(this));
    });

    if (bvh.length == 0) {
      var vh = block.attr('data-view-handlers');
      if (vh && _fpa.view_handlers[vh]) {
        _fpa.view_handlers[vh](block);
      }
    }
  },

  // Blocks marked with the class use-secure-view-on-links are checked
  // to find <a> links for filestore downloads or Redcap file downloads.
  // These are then set to use the secure viewer.
  setup_secure_view_links: function (block) {
    if (block.hasClass('use-secure-view-on-links-setup')) return;

    var inner = block.find('a');
    //For admins only, _fpa.state.user_can is undefined.
    if (_fpa.state.user_can && !_fpa.state.user_can.view_files_as_image) {
      inner = block.find('.use-secure-view-on-links a');
    }

    inner.each(function () {
      var href = $(this).attr('href');
      if (
        href &&
        href.indexOf('/nfs_store/downloads') >= 0 &&
        $(this).parents('.nfs-store-container-block').length == 0
      ) {
        $(this).addClass('use-secure-view');
      } else if (
        href &&
        href.indexOf('/redcap/project_user_requests/') >= 0 &&
        href.indexOf('/download_field_file/') >= 0 &&
        !$(this).hasClass('redcap-file-use-secure-view')
      ) {
        $(this).addClass('redcap-file-use-secure-view');
      }
    });

    block.addClass('use-secure-view-on-links-setup');

    // Ensure that the viewer is set up with the user's capabilities to view and download
    var sv_opt = { allow_actions: null };
    sv_opt.allow_actions = _fpa.state.user_can;

    var sv_sel = 'a.use-secure-view, a.redcap-file-use-secure-view';
    _fpa.secure_view.setup_links(block, sv_sel, sv_opt);
    block.on('click', sv_sel, function (ev) {
      ev.preventDefault();
    });
  },

  // Provide a filtered set of options in a select field, based on the selection of
  // another field. Used exclusively for protocol / sub-process / protocol-event forms at the moment
  // This handle both the initial setup and handling changes made to parent and dependent
  // select fields
  filtered_selector: function (block) {
    if (!block) block = $(document);
    var d = block.find('select[data-filters-selector]').not('.attached-filter');

    var do_filter = function (sel) {
      // get the child select fields this should affect
      var a = sel.attr('data-filters-selector');
      if (!a) return;

      var children = $(a);
      if (children.length === 0) return;

      // get the current value of the parent selector
      var v = sel.val();

      // in all the child select fields hide all possible options
      children.find('option[data-filter-id]').removeClass('filter-option-show').hide();
      // in all the child select fields re-show only those fields matching the parent selector
      var shown = children
        .find('option[data-filter-id="' + v + '"]')
        .addClass('filter-option-show')
        .show();
      // set attribute on the children, so we can sense this has changed (useful in features specs)
      children.attr('data-parent-filter-id', v);

      if (shown.length === 0) {
        children.addClass('no-child-items');
        children.find('option[value=""]').html('-none-');
      } else {
        children.removeClass('no-child-items');
        children.find('option[value=""]').html('-select-');
      }
      // now for each child select field reset it if the current option doesn't match
      // the new parent selection
      children.each(function () {
        // get the data-filter-id (which parent option this belongs to) for any selected items
        var ela = $(this).find('option:selected').attr('data-filter-id');
        // if this option doesn't match the new parent selection
        if (ela != v) {
          // reset the field
          $(this).val(null).removeClass('has-value');

          // If the parent selector has a value and we are resetting
          // the child, add a prevent-submit to prevent the action triggering another call
          if (v) $(this).addClass('prevent-submit');
        }
        do_filter($(this));
      });
    };

    d.each(function () {
      do_filter($(this));
    })
      .on('change', function () {
        do_filter($(this));
      })
      .addClass('attached-filter');
  },

  // Provide select filtering for select fields in user forms
  // Drive on optgroup, where the label is initially id/name and is split out
  // to just show the name and retain the id in an attribute
  // The select item that drives the change must have an attribute data-filters-select
  // with css selector pointing to the select element to be filtered on change
  // NOTE: disabled attribute is set to ensure chosen.js correctly hides options
  setup_form_filtered_select: function (block) {
    block
      .find('select[data-filters-select]')
      .not('.filters-select-attached')
      .each(function () {
        var $el = $(this);
        var filter_sel = $el.attr('data-filters-select');
        $el.on('change', function () {
          var val = $el.val();
          $(`${filter_sel} optgroup[data-group-num]`).hide().attr('disabled', 'disabled');
          $(`${filter_sel} optgroup[data-group-num="${val}"]`).show().attr('disabled', null);
          if ($(filter_sel).hasClass('attached-chosen')) {
            // Refresh the associate chosen.js values if chosen is attached to this field
            $(filter_sel).trigger('chosen:updated');
          }
        });

        var val = $el.val();
        $(`${filter_sel} optgroup[label]`)
          .each(function () {
            if (!$(this).attr('data-group-num')) {
              var l = $(this).attr('label');
              var ls = l.split('/', 2);
              var last = ls.length - 1;
              var first = 0;
              $(this).attr('label', ls[last]);
              $(this).attr('data-group-num', ls[first]);
            }
          })
          .hide().attr('disabled', 'disabled').attr('data-disabled', 'disabled');
        $(`${filter_sel} optgroup[data-group-num="${val}"]`).show().attr('disabled', null).attr('data-disabled', null);
        // Clear any of the options that are in a disabled group
        $(`${filter_sel} optgroup[disabled] option[selected="selected"]`).attr('selected', null)
        if ($(filter_sel).hasClass('attached-chosen')) {
          // Refresh the associate chosen.js values if chosen is attached to this field
          $(filter_sel).trigger('chosen:updated');
        }
        var new_val = $(`${filter_sel} option[selected="selected"]`).val();

        // Allow the value to be set - this is a necessary hack
        $(`${filter_sel} optgroup[label][data-disabled="disabled"]`).attr('disabled', null)
        $(filter_sel).val(new_val);
        $(filter_sel).parent().find('.chosen-container .chosen-single span').html('tracker').removeClass('chosen-default')
        console.log(`set filtered select ${filter_sel} to val: ${new_val} == ${$(filter_sel).val()}`)
        // end of hack

        window.setTimeout(function () {
          $($el).change()
        }, 1)

      })
      .addClass('filters-select-attached');
  },

  // Use the tablesorter on profile blocks.
  // This has not been generalized at this point and needs attention
  setup_tablesorter: function (block) {
    if (!block) block = $(document);
    var tss = block.find('.tablesorter').not('.attached-tablesorter');

    window.setTimeout(function () {
      tss.each(function () {
        var ts = $(this);

        var i = 0;
        var h = {};
        ts.find('thead tr:first th').each(function () {
          if ($(this).hasClass('no-sort')) {
            $(this).attr('title', null);
            $(this).attr('aria-label', null);
            h[i] = { sorter: false };
          }
          i++;
        });

        //{0: {sorter: false}}
        ts.tablesorter({ dateFormat: 'yyyy-mm-dd', headers: h }).addClass('attached-tablesorter');
      });
    }, 100);
  },

  setup_bootstrap_items: function (block) {
    if (!block) block = $(document);
    // In long admin indexes, this can be slow. Attempt to take it
    // out of the usual flow.
    window.setTimeout(function () {
      block.find('[data-toggle~="tooltip"]').not('.attached_bs').tooltip().addClass('attached_bs');
      block.find('[data-toggle~="popover"]').not('.attached_bs').popover().addClass('attached_bs');
      block.find('[data-show-popover="auto"]').not('.attached_bs').popover('show').addClass('attached_bs');
      block.find('.dropdown-toggle').not('.attached_bs').dropdown().addClass('attached_bs');

      block.find('table').not('.table').each(function () {
        var c = $(this).attr('class');
        if (c == null || c === '') $(this).addClass('table');
      });
    }, 600);
  },

  setup_data_toggles: function (block) {
    if (!block) block = $(document);

    block
      .find('a[href^="#mr-expander-"]')
      .not('.attached-hash-mr-expander')
      .each(function () {
        const href = $(this).attr('href');
        const re = new RegExp('mr-expander-([^:]+)');
        const matches = href.match(re);
        if (!matches) return;

        let new_href = `#caret-target-mr-expander-${matches[1]}:toggle-target-scrollto-target@mr-expander-${matches[1]}`;
        $(this).attr('href', new_href);

      }).addClass('attached-hash-mr-expander');


    block
      .find('a[href*="toggle-target-"]')
      .not('.attached-hash-toggle-target')
      .each(function () {
        const href = $(this).attr('href');
        const re = new RegExp('toggle-target-(.+)@([^:]+)');
        const matches = href.match(re);
        if (!matches) return;

        const toggle = matches[1].replaceAll('+', ' ');
        let target = matches[2];
        if (target[0] !== '.') target = `#${target}`;
        $(this).attr('data-toggle', toggle).attr('data-target', target);

      }).addClass('attached-hash-toggle-target');

    block
      .find('a[href*="click-target-"]')
      .not('.attached-hash-click-target')
      .on('click', function () {
        const href = $(this).attr('href');
        const re = new RegExp('click-target-([^:]+)');
        const matches = href.match(re);
        if (!matches) return;

        let target = matches[1];
        if (!target) return;

        if (target[0] !== '.') target = `#${target}`;
        if (target.indexOf('!last') > 0) {
          target = target.replaceAll('!last', '')
          var last = true;
          // Search on id attribute, since jQuery will only return a single
          // result if directly calling with #element-id 
          if (target[0] === '#') target = `[id="${target.replace('#', '')}"]`;
        }

        let $target = $(target);
        // If there is the target within this common-template-item block (if we are in one)
        // use that as the target. Otherwise, just use the target exactly as specified.
        var $pos = $(this).parents('.common-template-item').find(target);
        if ($pos.length) {
          $target = $pos;
        }
        else {
          $pos = $(this).parents('.master-panel').find(target);
          if ($pos.length) $target = $pos;
        }

        // Fallback: if no direct id match was found, look for an element carrying
        // a data-alt-click-id alias (used by contains.resources panels to maintain
        // backwards-compat with pre-PR-#1182 resource-based tab ids).
        if (!$target.length && target[0] === '#') {
          const altId = target.replace('#', '');
          $target = $(`[data-alt-click-id="${altId}"]`);
        }

        if (last) $target = $target.last();

        $target.click();

      }).addClass('attached-hash-click-target');

    block
      .find('a[href*="caret-target-"]')
      .not('.attached-hash-caret-target')
      .on('click', function () {
        const href = $(this).attr('href');
        const re = new RegExp('caret-target-([^:]+)');
        const matches = href.match(re);
        if (!matches) return;

        let target = matches[1];
        if (!target) return;

        if (target[0] !== '.') target = `#${target}`;
        if (target.indexOf('!last') > 0) {
          target = target.replaceAll('!last', '')
          var last = true;
          // Search on id attribute, since jQuery will only return a single
          // result if directly calling with #element-id 
          if (target[0] === '#') target = `[id="${target.replace('#', '')}"]`;
        }
        // If there is the target within this common-template-item block (if we are in one)
        // use that as the target. Otherwise, just use the target exactly as specified.
        var $target = $(target);
        var $pos = $(this).parents('.common-template-item').find(target);
        if ($pos.length) {
          $target = $pos;
        }
        else {
          $pos = $(this).parents('.master-panel').find(target);
          if ($pos.length) $target = $pos;
        }

        if (last) $target = $target.last();

        // Only click the target if the caret is marked as collapsed currently
        if ($target.filter('.caret-target-collapsed').length) {
          $target.click();

          $target.parents('.expandable-target').first().not('.expanded').click();
        }
      }).addClass('attached-hash-caret-target');

    block
      .find('a[href*="add-activity-button-"]')
      .not('.attached-add-activity-button')
      .each(function () {
        var _this = this;
        var $this = $(this);
        const href = $(this).attr('href');
        const re = new RegExp('add-activity-button-([^:]+)');
        const matches = href.match(re);
        if (!matches) return;

        let target = matches[1];
        if (!target) return;

        target = `.activity-logs-header a.add-item-button[data-extra-log-type="${target}"]`;

        window.setTimeout(function () {
          var $target = $this.parents('.activity-logs-generic-block').find(target);
          var disabled = $target.length === 0 || !$target.is(':visible');
          $this.attr('disabled', disabled);
          _this.add_activity_button = $target;
        }, 1000)
      })
      .on('click', function () {
        const $target = this.add_activity_button;
        if ($target.is(':visible')) $target.click();
      }).addClass('attached-add-activity-button');

    block
      .find('[data-toggle~="clear"]')
      .not('.attached-datatoggle-clear')
      .on('click', function () {
        if ($(this).attr('disabled')) return;
        var a = $(this).attr('data-target');
        var el = $(a).html('');
        if (el.hasClass('collapse')) el.removeClass('in');
        else el.addClass('hidden');
      })
      .addClass('attached-datatoggle-clear');

    block
      .find('[data-toggle~="unhide"]')
      .not('.attached-datatoggle-uh')
      .on('click', function () {
        if ($(this).attr('disabled')) return;
        var a = $(this).attr('data-target');
        $(a).removeClass('hidden');
      })
      .addClass('attached-datatoggle-uh');

    block
      .find('[data-toggle~="uncollapse"]')
      .not('.attached-datatoggle-uncoll')
      .on('click', function () {
        if ($(this).attr('disabled')) return;
        var a = $(this).attr('data-target');
        $(a).collapse('show');
      })
      .addClass('attached-datatoggle-uncoll');

    block
      .find('a.scroll-to-master')
      .not('.attached-datatoggle-stm')
      .on('click', function () {
        if ($(this).attr('disabled')) return;
        var a;
        if (block.hasClass('panel-collapse')) a = block;
        else a = block.parents('.panel-collapse').first();

        _fpa.utils.scrollTo(a, 100, -60);
      })
      .addClass('attached-datatoggle-stm');

    block
      .find('[data-toggle~="scrollto-target"]')
      .not('.attached-datatoggle-stt')
      .on('click', function () {
        if ($(this).attr('disabled')) return;
        var target = $(this).attr('data-target');
        if (!target) return;

        if (target.indexOf('!last') > 0) {
          target = target.replaceAll('!last', '')
          var last = true;
          // Search on id attribute, since jQuery will only return a single
          // result if directly calling with #element-id 
          if (target[0] === '#') target = `[id="${target.replace('#', '')}"]`;
        }

        // If there is the target within this common-template-item block (if we are in one)
        // use that as the target. Otherwise, just use the target exactly as specified.
        const $pos = $(this).parents('.common-template-item').find(target);
        if ($pos.length) {
          target = $pos;
        }

        let $target = $(target);
        if (last) $target = $target.last();

        _fpa.utils.jump_to_linked_item($target);
      })
      .addClass('attached-datatoggle-stt');

    block
      .find('[data-toggle~="show-modal"]')
      .not('.attached-datatoggle-show-modal')
      .on('click', function () {
        if ($(this).attr('disabled')) return;
        var a = $(this).attr('data-target');
        _fpa.show_modal(a);
      })
      .addClass('attached-datatoggle-show-modal');

    block
      .find('[data-prevent-on-collapse="true"]')
      .not('.attached-prevent-on-collapse')
      .on('click', function (ev) {
        if ($(this).attr('disabled')) return;
        if (!$(this).hasClass('collapse')) {
          ev.preventDefault();
        }
      })
      .addClass('attached-prevent-on-collapse');

    block
      .find('[data-toggle~="uncollapse-target-parents"]')
      .not('.attached-uncparents')
      .on('click', function () {
        if ($(this).attr('disabled')) return;

        var a;
        var f = $(this).parents('[data-form-container]');
        if (f.length == 1) {
          a = f.attr('data-form-container');
        } else a = $(this).attr('data-target');

        if (!a || a == '') {
          a = $(this).attr('data-result-target');
        }

        if (!a || a == '') return;

        // Now show each of the collapsed parents
        $(a)
          .parents('.collapse')
          .each(function () {
            $(this).collapse('show');
            const id = $(this).attr('id');
            const links = $(`a[data-target="#${id}"]`).parents('.nav').find('.tabs-close-others a[data-target]').not(`.collapsed`).not(`[data-target="#${id}"]`)
            // If this target is pointed to by a tab bar that only allows a single item to be open
            // run through the other tabs to make sure their targets get collapsed
            links.each(function () {
              $($(this).attr('data-target')).collapse('hide');
            });
          });

      })
      .addClass('attached-uncparents');

    block
      .find(
        '[data-toggle~="scrollto-result"], [data-toggle~="collapse"].scroll-to-expanded, [data-toggle~="uncollapse"].always-scroll-to-expanded '
      )
      .not('.attached-datatoggle-str')
      .on('click', function () {
        if ($(this).attr('disabled')) return;
        if (
          ($(this).hasClass('scroll-to-expanded') && !$(this).hasClass('collapsed')) ||
          $(this).hasClass('no-scroll-on-collapse')
        )
          return;

        if ($(this).hasClass('prevent-autoclick-scroll') && $(this).hasClass('auto-clicked')) {
          $(this).removeClass('prevent-autoclick-scroll');
          return;
        }

        var a;
        var f = $(this).parents('[data-form-container]');
        if (f.length == 1) {
          a = f.attr('data-form-container');
        } else a = $(this).attr('data-target');

        if (!a || a == '') {
          a = $(this).attr('data-result-target');
        }

        if (!a) return;

        if (a.indexOf('!last') > 0) {
          a = a.replaceAll('!last', '')
          var last = true;
          // Search on id attribute, since jQuery will only return a single
          // result if directly calling with #element-id 
          if (a[0] === '#') a = `[id="${a.replace('#', '')}"]`;
        }

        // Only jump to the target if the current top and bottom of the block are off screen. Usually we
        // attempt to do this so that users do not have to constantly scroll an edit block into view just to type
        // some data.
        // This is approximate, since forms typically make the block larger, but we are trying to avoid unnecessary
        // scrolling, to keep the page from jumping around for the user where possible.
        // Note that the timeout is set to ensure collapse sections have had time to grow to full height

        var attempt_count = 0;
        var doscroll = function () {
          var $a = $(a);
          if (last) $a = $a.last();
          var rect = $a.get(0);
          if (attempt_count > 10) {
            return;
          }
          if (!rect) {
            attempt_count++;
            window.setTimeout(function () {
              doscroll();
            }, 250);
            return;
          }
          rect = rect.getBoundingClientRect();

          if (rect.height < 6) {
            attempt_count++;
            window.setTimeout(function () {
              doscroll();
            }, 250);
            return;
          }

          var not_visible = !(rect.top >= 0 && 1.25 * rect.bottom < $(window).height());
          if (not_visible) {
            _fpa.utils.jump_to_linked_item(a, -150, { no_highlight: true });
          }
        };

        window.setTimeout(function () {
          doscroll();
        }, 250);
      })
      .addClass('attached-datatoggle-str');

    var exp = block
      .find('[data-toggle~="expandable"]')
      .not('.attached-datatoggle-exp')
      .addClass('attached-datatoggle-exp');

    exp.on('click', function (ev) {
      var ts = ['INPUT', 'SELECT', 'TEXTAREA', 'A', 'BUTTON', 'LABEL', 'FORM', '.browse-container'];
      var bad_target = ts.indexOf(ev.target.nodeName) >= 0 || $(ev.target).parents(ts.join(', ')).length > 0;

      if ($(this).attr('disabled') || bad_target) return;
      _fpa.form_utils.toggle_expandable($(this));
    });

    // call a function on click - name the function 'something' or 'something.other' to call
    // _fpa.something(block, data) or _fpa.something.other(block, data)
    // data is produced by parsing the clicked element's data- attributes
    block
      .find('[data-on-click-call]')
      .not('.attached-toggle_on_click_call')
      .on('click', function () {
        if ($(this).attr('disabled')) return;
        _fpa.form_utils.toggle_on_click_call($(this));
      })
      .addClass('attached-toggle_on_click_call');

    block
      .find('[data-result-callback]')
      .not('.attached-toggle_on_result_callback')
      .on('click', function () {
        if ($(this).attr('disabled')) return;
        var cb = $(this).attr('data-result-callback');
        var cbc = cb.split('.');
        if (cbc[1]) {
          $(this)[0].app_callback = _fpa[cbc[0]][cbc[1]];
        } else {
          $(this)[0].app_callback = _fpa[cbc[0]];
        }
      })
      .addClass('attached-toggle_on_result_callback');

    // this will render a template or partial at some location in the dom
    // comma separate a list of template@domloc to show multiple items for a single click activity
    // data-on-click-show="phone_record-partial@#domid, another-partial@#activity-log2"
    block
      .find('[data-on-click-show]')
      .not('.attached-toggle_on_click_show')
      .on('click', function () {
        if ($(this).attr('disabled')) return;
        _fpa.form_utils.toggle_on_click_show($(this));
      })
      .addClass('attached-toggle_on_click_show');

    block
      .find('[data-toggle~="clear-content"]')
      .not('.attached-datatoggle-cc')
      .on('click', function () {
        if ($(this).attr('disabled')) return;
        var a = $(this).attr('data-target');
        _fpa.form_utils.clear_content($(a));
      })
      .addClass('attached-datatoggle-cc');

    block
      .find('[data-toggle-caret]')
      .not('.attached-toggle_caret')
      .on('click', function () {
        if ($(this).hasClass('glyphicon-triangle-right')) {
          var el = $(this);
          $(this).removeClass('glyphicon-triangle-right caret-target-collapsed');
          $(this).addClass('glyphicon-triangle-bottom caret-target-expanded');
          var t = $(this).attr('data-target');
          var tel = t && $(t);
          window.setTimeout(function () {
            el.attr('disabled', true);
            if (tel && tel.find('.list-group-item').length) {
              _fpa.form_utils.format_block(tel.parent());
            }
          }, 10);
        } else {
          var el = $(this);
          $(this).addClass('glyphicon-triangle-right caret-target-collapsed');
          $(this).removeClass('glyphicon-triangle-bottom caret-target-expanded');
          var t = $(this).attr('data-result-target');
          if (t) $(t).html('');
          window.setTimeout(function () {
            el.attr('disabled', false);
          }, 10);
        }
      })
      .addClass('attached-toggle_caret');
  },

  mask_inputs: function (block) {
    block.find('[pattern]').each(function () {
      var p = $(this).attr('pattern');
      if (!p || p == '') {
        $(this).removeAttr('pattern');
      }
    });

    block
      .find('[pattern]')
      .not('.attached-datatoggle-pattern, [type="password"], .no-mask')
      .each(function () {
        var p = $(this).attr('pattern');
        var t = $(this).attr('type');
        var d = $(this).attr('data-mask');
        var m;
        if ((!d || d === '') && p && p !== '') {
          if (t != 'text' && t != 'datepicker' && t != 'date') {
            $(this).attr('type', 'text');
            $(this).attr('data-unmask', t);
          }
          m = _fpa.masker.mask_from_pattern(p);

          $(this).attr('data-mask', m.mask);
          $(this).addClass('is-masking');
          $(this).mask(m.mask, { translation: m.translation, reverse: m.reverse });
          $(this).addClass('is-masked');
          $(this).removeClass('is-masking');
        }
      })
      .addClass('attached-datatoggle-pattern');

    block
      .find('[pattern].attached-datatoggle-pattern')
      .not('.is-masked')
      .each(function () {
        var el = $(this);
        var v = el.val();
        if (v && v !== '') {
          var res = el.masked(v);
          el.val(res);
        }
      })
      .addClass('is-masked');

    block
      .find('input.time-entry')
      .not('is-time-masked')
      .each(function () {
        const $field = $(this);
        $field.timepicker({
          timeFormat: 'h:mm p',
          interval: 15,
          minTime: '12:00am',
          maxTime: '11:59pm',
          startTime: '12:00am',
          dynamic: true,
          dropdown: true,
          scrollbar: true,
          default: 'now',
          change: function (time) {
            window.setTimeout(function () {
              $field.change()
            }, 10);
          }
        });
      });
  },

  setup_datepickers: function (block) {
    // force date type fields to use the date picker by making them fall back to text
    block.find('input[type="date"]').each(function () {
      const datePicker = $(this);
      if (datePicker.prop('type') === 'date') {
        datePicker.addClass('force-datepicker');
      }
      datePicker.prop('type', 'datepicker').prop('autocomplete', 'off');
    });

    // start by setting the date fields to show the date using the locale
    // only for the
    block
      .find('input[type="datepicker"]')
      .not('.date-is-local')
      .each(function () {
        var v = $(this).val();

        if (!_fpa.utils.is_blank(v)) {
          var d = _fpa.utils.YMDtoLocale(v);
          $(this).val(d);
        }
        $(this).addClass('date-is-local').prop('autocomplete', 'off');
      });

    // finally, set up datepickers on any fields that don't already have them
    block
      .find('input.force-datepicker, input[type="datepicker"]')
      .not('.attached-datepicker')
      .each(function () {
        $(this).datepicker({
          startView: 2,
          clearBtn: true,
          autoclose: true,
          todayHighlight: true,
          todayBtn: 'linked',
          format: _fpa.state.current_user_preference.date_format,
        });

        $(this).on('click', function () {
          $(this).datepicker('show');
        });

        $(this).on('keypress', function () {
          $(this).datepicker('hide');
        });

        // Automatically format the date on / being entered by hand,
        // making it easy to type 9/7/1963 and get 09/07/1963
        $(this).on('keyup', function (e) {
          var key = e.which;

          if (key == 191) {
            var v = $(this).val();
            var vparts = v.split('/');
            for (var i in vparts) {
              var vp = vparts[i];
              if (i > 1) break;
              if (vp == null || vp == '') break;
              if (vp.length < 2) vparts[i] = '0' + vp;
            }
            $(this).val(vparts.join('/'));
          }
        });

        $(this).mask('09/09/0000', { translation: _fpa.masker.translation, placeholder: '__/__/____' });
        $(this).addClass('attached-datepicker date-is-local');
      });

    block
      .find('.field-datetime-combo')
      .not('.datetime-setup')
      .each(function () {
        var de = $(this).find('.date-entry');
        var te = $(this).find('.time-entry');
        var he = $(this).find('input[type="hidden"]');

        var dres = null;
        var tres = null;

        de.on('blur change', function () {
          set_hidden_field();
        });

        te.on('blur change', function () {
          set_hidden_field();
        });

        var set_hidden_field = function () {
          tres = te.val();
          dres = de.val();

          if (dres && tres) {
            var text = `${dres} ${tres} UTC`;
          } else if (dres) {
            var text = `${dres}`;
          } else {
            var text = '';
          }
          he.val(text);
        };

        set_hidden_field();
      })
      .addClass('datetime-setup');
  },

  list_view: function (block) {
    var all_blocks = block.parents('.common-template-list').first().find('.common-template-item');
    all_blocks.removeClass('col-lg-6').addClass('col-lg-12 col-lg-offset-6');
    _fpa.form_utils.resize_children(block);
  },

  sort_blocks: function (block, sort_rev) {
    // Sort dom elements within the block's parent,
    // based on the value of the data attribute specified by data-sort-desc in a child of the current block
    // For example:
    // data-sort-desc="data-item-rank"
    // will sort all blocks in the parent of this block with the attribute data-sort-desc, using the
    // value from a child of each block with the data attribute data-item-rank, for example
    // data-item-rank="10"
    // The sort will automatically sort on string, numeric or date/time values
    var sort_block = block;
    var s = sort_block.attr('data-sort-desc');
    if (!s) {
      sort_block = sort_block.find('[data-sort-desc]').first();
      if (sort_block.length) s = sort_block.attr('data-sort-desc');
    }
    if (!s) {
      sort_block = sort_block.find('[data-sub-list]');
      sort_block = sort_block.find('[data-sort-desc]').first();
      if (sort_block.length) s = sort_block.attr('data-sort-desc');
    }

    if (s) {
      var descp = sort_block.parent();
      sort_rev = sort_rev || descp.attr('data-sort-reverse');

      var $sort_els = descp.find('[data-sort-desc]');
      var $sort_marker = descp.find('.sort-marker').first();

      if ($sort_marker.length == 0) {
        $sort_els.first().before($('<div class="sort-marker"></div>'));
        $sort_marker = descp.find('.sort-marker').first();
      }

      $sort_els
        .sort(function (a, b) {
          var bres = $(b)
            .find('[' + s + ']')
            .attr(s);
          var ares = $(a)
            .find('[' + s + ']')
            .attr(s);

          if (bres == null) bres = $(b).attr(s);
          if (ares == null) ares = $(a).attr(s);

          if (bres) {
            var bboth = bres.split('--');
            if (bboth[1] == null) bboth[1] = '';
            bres = _fpa.utils.ISOdatetoTimestamp(bboth[0]) + bboth[1];
          }

          if (ares) {
            var aboth = ares.split('--');
            if (aboth[1] == null) aboth[1] = '';
            ares = _fpa.utils.ISOdatetoTimestamp(aboth[0]) + aboth[1];
          }

          if (ares == null || ares == '') return -1;
          if (bres == null || bres == '') return 1;
          // Force to a number if it is equivalent to the original string
          var n = parseFloat(ares);
          if (ares == n) ares = n;
          n = parseFloat(bres);
          if (bres == n) bres = n;

          var retdir = sort_rev ? -1 : 1;

          if (bres > ares) {
            return retdir;
          }
          if (bres < ares) {
            return -1 * retdir;
          }
          return 0;
        })
        .insertAfter($sort_marker);
    }
  },

  setup_dialog_before_buttons: function (block) {
    block
      .find('.in-form-dialog-btn')
      .not('.attached-dialog-before-button')
      .on('click', function () {
        var button_container = $(this).parents('.dialog-btn-container');
        $('.in-form-dialog').collapse('hide');
        $('.dialog-btn-container').show();
        button_container.prev('.in-form-dialog').collapse('show');
        button_container.hide();
      })
      .addClass('attached-dialog-before-button');
  },

  setup_extra_actions: function (block) {
    block
      .find('.collapse')
      .not('.attached-force-collapse, .no-force-collapse')
      .each(function () {
        var el = $(this);
        el.on('show.bs.collapse', function () {
          el.removeClass('hidden');
        });
        el.on('shown.bs.collapse', function () {
          el.removeClass('hidden');
          $(this).find('a.on-show-auto-click').not('.auto-clicked').addClass('auto-clicked').click();
        });
        el.on('hide.bs.collapse', function () { });
      })
      .addClass('attached-force-collapse');

    // Handle auto opening of links in tab panels
    block
      .find('[data-toggle="tab"]')
      .not('.attached-tab-show')
      .on('show.bs.tab', function () {
        $($(this).attr('href')).find('a.on-show-auto-click').not('.auto-clicked').addClass('auto-clicked').click();
      })
      .addClass('attached-tab-show');

    // Handle auto opening of links in tab panels when the initial panel is already open
    block
      .find('[data-toggle="tab"][aria-expanded="true"]')
      .not('.attached-tab-init')
      .each(function () {
        $($(this).attr('href')).find('a.on-show-auto-click').not('.auto-clicked').addClass('auto-clicked').click();
      })
      .addClass('attached-tab-init');

    block
      .find('[data-add-icon]')
      .not('.attached-add-icon')
      .each(function () {
        var icon = $(this).attr('data-add-icon');
        var title = $(this).attr('title');
        $(this).attr('title', null);

        var action = $(this).attr('data-show-modal');

        if (action) {
          var h = $(
            '<a class="add-icon glyphicon glyphicon-' + icon + '" href="#" data-show-modal="' + action + '"></a>'
          );
          $(this).append(h);
          h.click(function (ev) {
            ev.preventDefault();
            var id = $(this).attr('data-show-modal');
            _fpa.show_modal($(id).html(), title);
          });
        } else {
          var h = $(
            `<a data-toggle="popover" data-content="${title}" class="add-icon glyphicon glyphicon-${icon}"></a>`
          );
          $(this).append(h);
          h.popover({ trigger: 'hover click', placement: 'bottom' });
        }
      })
      .addClass('attached-add-icon');

    _fpa.form_utils.sort_blocks(block);

    //block.updatePolyfill();

    block
      .find('input,select,checkbox,textarea')
      .not('[type="submit"],.form-control,.ff')
      .addClass('form-control input-sm ff');
    block.find('.typeahead').css({ width: '100%' });
    block.find('form').not('.form-formatted').addClass('form-inline');

    block
      .find('textarea.auto-grow')
      .not('.attached-auto-grow')
      .each(function () {
        $(this).on('keypress, change', function () {
          $(this).get(0).style.height = '5px';
          $(this).get(0).style.height = $(this).get(0).scrollHeight + 5 + 'px';
        });
      })
      .addClass('attached-auto-grow');

    block
      .find('input.college-input.typeahead')
      .not('.attached-college_ta')
      .addClass('attached-college_ta')
      .each(function () {
        var el = $(this);
        _fpa.cache.get_definition('colleges', function () {
          _fpa.form_utils.setup_typeahead(el, 'colleges', 'colleges');
        });
      });

    block
      .find('input.creatable-select-input.typeahead')
      .not('.attached-creatable-select_ta')
      .addClass('attached-creatable-select_ta')
      .each(function () {
        var el = $(this);
        var rawItems = el.attr('data-creatable-items');
        if (rawItems) {
          var items = JSON.parse(rawItems);
          var fieldName = el.attr('data-attr-name');
          el.data('creatable-select-items', items);

          var form = el.closest('form');
          if (form.length && !form.hasClass('attached-creatable-select-submit')) {
            form
              .addClass('attached-creatable-select-submit')
              .on('submit', function () {
                $(this)
                  .find('input.creatable-select-input.typeahead')
                  .each(function () {
                    var input = $(this);
                    var inputItems = input.data('creatable-select-items') || [];
                    if (!inputItems.length || typeof inputItems[0] !== 'object') return;

                    var selectedValue = input.attr('data-creatable-selected-value');
                    if (selectedValue !== undefined) {
                      // User selected an existing item from typeahead — submit its value (e.g. id)
                      input.val(selectedValue);
                    } else {
                      // User typed freeform text not matching any suggestion — mark as new
                      var rawValue = input.val();
                      var newPrefix = input.attr('data-creatable-new-prefix') || '__creatable_new__';
                      if (rawValue && rawValue !== '') {
                        input.val(newPrefix + rawValue);
                      }
                    }
                  });
              });
          }
          _fpa.form_utils.setup_typeahead(el, items, fieldName);
        }
      });

    block
      .find('[data-format-date-local="true"]')
      .not('.formatted-date-local')
      .each(function () {
        var text = $(this).html();
        // text = text.replace(' UTC', 'Z').replace(' ', 'T');
        var d = _fpa.utils.YMDtoLocale(text);
        $(this).html(d);
      })
      .addClass('formatted-date-local');

    block
      .find('[data-format-datetime-local="true"]')
      .not('.formatted-datetime-local')
      .each(function () {
        var text = $(this).html();
        // text = text.replace(' UTC', 'Z').replace(' ', 'T');
        var d = _fpa.utils.YMDtimeToLocale(text);
        $(this).html(d);
      })
      .addClass('formatted-datetime-local');

    var uc = block.find('.uncollapse-children');
    uc.find('.collapse').collapse('show');
    window.setTimeout(function () {
      _fpa.form_utils.resize_labels(uc);
    }, 200);

    _fpa.form_utils.setup_open_in_tab();

    $('a[href$="#open-in-sidebar"]')
      .not('.added-open')
      .each(function () {
        // Protect against being in an editor
        if ($(this).parents('.edit-as-custom').length) return;

        $(this)
          .attr('target', '_blank')
          .attr('data-remote', 'true')
          .attr('data-toggle', 'uncollapse')
          .attr('data-target', '#help-sidebar')
          .attr('data-working-target', '#help-sidebar-body');

        let href = $(this).attr('href').replace('#open-in-sidebar', '');

        // Prevent the outer page reloading
        $(this).parents('.standalone-page-col').attr('data-no-load', 'true');

        if (href.indexOf('display_as=embedded') < 0) {
          let sym = href.indexOf('?') > 0 ? '&' : '?';
          $(this).attr('href', `${href}${sym}display_as=embedded&display_embed_where=sidebar&#open-in-sidebar`);
        }

        $(this).click(function (ev) {
          $('#help-sidebar').collapse('show');
          ev.preventDefault();
        });
      })
      .addClass('added-open');

    $('a[href$="#open-embedded-report"]')
      .not('.added-open-er')
      .each(function () {
        // Protect against being in an editor
        if ($(this).parents('.edit-as-custom').length) return;

        var url = $(this).attr('href');
        url = url.replace('#open-embedded-report', '');
        url = url.replace('embed=true', '');
        if (url.indexOf('?') >= 0) {
          url = `${url}&embed=true#open-embedded-report`;
        } else {
          url = `${url}?embed=true#open-embedded-report`;
        }

        $(this)
          .attr('href', url)
          .attr('data-remote', 'true')
          .attr('data-preprocessor', 'embedded_report')
          .attr('data-parent', 'primary-modal')
          .attr('data-result-target', '#modal_results_block')
          .attr('data-target', '#modal_results_block')
          .attr('data-target-force', 'true');
      })
      .addClass('added-open-er');
  },

  setup_open_in_tab: () => {
    $('a[href$="#open-in-new-tab"], a[href^="mailto:"], a[href^="tel:"]')
      .not('.added-open-nt')
      .each(function () {
        if ($(this).parents('#help-doc-content, .help-doc-content').length) return;
        // Protect against being in an editor
        if ($(this).parents('.edit-as-custom').length) return;

        $(this).attr('target', '_blank');
        if ($(this).find('.glyphicon-new-window').length) return;
        $(this).append(' <i class="glyphicon glyphicon-new-window"></i>');
      })
      .addClass('added-open-nt');
  },

  setup_open_tab_before_requests: function (block) {
    block
      .find('a[data-open-tab-before-request]')
      .not('.setup-open-tab-br')
      .each(function () {
        $(this).on('click', function (ev) {
          const done_class = 'opened-tab-before-request';
          var elid = $(this).attr('data-open-tab-before-request');
          var tab_el = $(this).parents(`.panel-collapse`).find(elid)
          if (tab_el.length === 0)
            tab_el = $(elid);
          if (tab_el.length === 0 || !tab_el.hasClass('collapsed')) return;

          ev.preventDefault();
          $(this).addClass('prevent-first-ajax');

          // Attach a post callback to the tab's target panel
          var panel_el = $(tab_el.attr('data-target'));
          // Save the current link
          var click_a = $(this);
          click_a.removeClass(done_class);

          // In the future click the original link again, which will run through the ajax call
          // and then quit because the panel is not collapsed.
          // Provide an option to drive this from the original callback, or
          // if the panel has been opened manually in the past, just a delay.
          panel_el[0].app_post_callback = function () {
            if (click_a.hasClass(done_class)) return;

            click_a.click();
            click_a.addClass(done_class);
          };
          window.setTimeout(function () {
            if (click_a.hasClass(done_class)) return;

            click_a.click();
            click_a.addClass(done_class);
          }, 1000)

          // Trigger a click on this tab
          tab_el.click();

        });
      })
      .addClass('setup-open-tab-br');
  },

  setup_drag_and_drop: function (block) {
    block
      .find('.make-sortable')
      .not('.made-sortable')
      .each(function () {
        var $this = $(this);
        var $sortable_block = $(this).find('.sortable-block');
        var $sortable_block_trash = $(this).find('.sortable-block-trash');

        var get_data_from = $sortable_block.attr('data-get-data-from');
        var items_as = $sortable_block.attr('data-items-as') || 'li';
        var items_splitter = $sortable_block.attr('data-items-splitter') || ' ';

        if (get_data_from) {
          var $get_data_from = $(get_data_from);

          var add_item = function (item) {
            var $new_item = $(`<${items_as} data-field-name="${item}">${item}<div class="sb-subitem"></div></${items_as}>`);
            $sortable_block.append($new_item);
          };

          var refresh_from_orig_data = function () {
            var items = $get_data_from.val().split(/[^a-zA-Z0-9_]+/);
            $sortable_block.html('');
            for (var i in items) {
              var item = items[i];
              if (!item || item.trim() == '') continue;
              add_item(item);
            }
          };

          refresh_from_orig_data();

          $get_data_from.on('blur', function () {
            refresh_from_orig_data();
          });
        }

        var refresh_orig_data = function () {
          var texts = [];
          $sortable_block.find(items_as).each(function () {
            // Get the first text element only
            texts.push($(this).attr('data-field-name'));
          });
          $get_data_from.val(texts.join(items_splitter));
        };

        Sortable.create($sortable_block[0], {
          group: {
            name: 'list',
            put: ['trash'],
          },
          onUpdate: function (ev) {
            refresh_orig_data();
          },
          onRemove: function (ev) {
            refresh_orig_data();
          },
        });

        Sortable.create($sortable_block_trash[0], {
          group: {
            name: 'trash',
            put: ['list'],
          },
        });

        var $item_val_add = $this.find('.sortable-add-item-text');
        $item_val_add_btn = $this.find('.sortable-add-item');
        $item_val_add_btn.on('click', function () {
          var val = $item_val_add.val();
          if (!val || val.trim() == '') return;

          add_item(val);
          $item_val_add.val('');
          refresh_orig_data();
        });

        $item_val_add.on('keypress', function (ev) {
          if (ev.keyCode == 13) $item_val_add_btn.trigger('click');
        });
      })
      .addClass('made-sortable');
  },

  // Set up icons to allow copy to clipboard
  setup_copy_blocks: function (block) {

    $(block).find('.copy-block-button')
      .not('.added-copy-block-handler')
      .each(function () {
        $(this).on('click', function (e) {
          e.preventDefault();
          var text = $(this).attr('data-copy-text');
          // Decode HTML entities
          var textarea = document.createElement('textarea');
          textarea.innerHTML = text;
          text = textarea.value;
          if (navigator.clipboard && navigator.clipboard.writeText) {
            navigator.clipboard.writeText(text).then(function () {
              _fpa.flash_notice('Copied to clipboard');
            }).catch(function () {
              _fpa.flash_notice('Failed to copy to clipboard');
            });
          } else {
            // Fallback for older browsers
            textarea.value = text;
            textarea.style.position = 'fixed';
            textarea.style.left = '-9999px';
            document.body.appendChild(textarea);
            textarea.select();
            document.execCommand('copy');
            document.body.removeChild(textarea);
            _fpa.flash_notice('Copied to clipboard');
          }
        })
      })
      .addClass('added-copy-block-handler');
  },

  setup_sub_lists: function (block) {
    block
      .find('.sublist-filter-selectors')
      .not('.formatted-slfs')
      .each(function () {
        $(this).on('click', '.filter-switch', function (ev) {
          ev.preventDefault();
          _fpa.form_utils.handle_sub_list_filters($(this));
        });

        $(this)
          .find('.filter-switch')
          .each(function () {
            _fpa.form_utils.handle_sub_list_filters($(this), true);
          });

        $(this).on('click', '.filter-switch-all', function (ev) {
          if ($(this).hasClass('filter-all-active')) {
            $(this).parent().find('.filter-switch').not('.active').click();
            $(this).removeClass('filter-all-active');
            $(this).removeClass('glyphicon-plus');
            $(this).addClass('glyphicon-minus');
          } else {
            $(this).parent().find('.filter-switch.active').click();
            $(this).addClass('filter-all-active');
            $(this).addClass('glyphicon-plus');
            $(this).removeClass('glyphicon-minus');
          }
        });
      })
      .addClass('formatted-slfs');

    block
      .find('.sublist-order-selector')
      .not('.formatted-slfs')
      .each(function () {
        $(this).on('click', '.order-switch', function (ev) {
          ev.preventDefault();
          _fpa.form_utils.handle_sub_list_order($(this));
          var sl = $(this).attr('data-order-sub-list');
          var $targets = $('[data-sub-list="' + sl + '"] .common-template-item, [data-sub-list="' + sl + '"] .new-block');
          _fpa.form_utils.resize_children($targets.parents('[data-sub-list="' + sl + '"]').parent());
        });
      })
      .addClass('formatted-slfs');


    block
      .find('.sublist-expander-selector')
      .not('.formatted-slfs')
      .each(function () {
        $(this).on('click', '.expander-switch', function (ev) {
          ev.preventDefault();
          _fpa.form_utils.handle_sub_list_expander($(this));
          var sl = $(this).attr('data-order-sub-list');
          var $targets = $('[data-sub-list="' + sl + '"] .common-template-item, [data-sub-list="' + sl + '"] .new-block');
          _fpa.form_utils.resize_children($targets.parents('[data-sub-list="' + sl + '"]').parent());
        });
      })
      .addClass('formatted-slfs');

    block
      .find('.sublist-layout-selectors')
      .not('.formatted-slfs')
      .each(function () {
        $(this).on('click', '.layout-switch', function (ev) {
          ev.preventDefault();
          _fpa.form_utils.handle_sub_list_layout($(this));
        });
      })
      .addClass('formatted-slfs');

    // For each sublist-controls block: toggle filter selectors, and inject a clone of the
    // source perspectives div (kept outside the AJAX-replaced block) so perspectives buttons
    // appear alongside the filter selectors on every load/reload.
    block
      .find('.sublist-controls')
      .not('.formatted-perspectives')
      .each(function () {
        var $controls = $(this);

        // Toggle the filter selectors panel when the toggle button is clicked.
        $controls.on('click', '.sublist-filter-toggle', function (ev) {
          ev.preventDefault();
          $controls.find('.sublist-filter-selectors').toggleClass('hidden');
          if ($(this).hasClass('glyphicon-triangle-right')) {
            $(this).removeClass('glyphicon-triangle-right').addClass('glyphicon-triangle-left');
          } else {
            $(this).removeClass('glyphicon-triangle-left').addClass('glyphicon-triangle-right');
          }
        });

        // Clone the source perspectives div (which lives outside the AJAX-replaced resource
        // block) and prepend it to this sublist-controls so perspectives appear alongside
        // the filter toggle button on every load/reload.
        var $resourceBlock = $controls.closest('[data-sub-for-root]');
        if ($resourceBlock.length) {
          var $source = $resourceBlock.prevAll('.activity-log-perspectives--source').first();
          if ($source.length) {
            $controls.find('.activity-log-perspectives--injected').remove();
            var $clone = $source.clone(true, true)
              .removeClass('activity-log-perspectives--source')
              .addClass('activity-log-perspectives--injected');
            // Restore the active button from the slug stored on the --source div.
            var activePersp = $source.attr('data-active-perspective');
            if (activePersp !== undefined) {
              $clone.find('.activity-log-perspectives__btn').removeClass('active');
              $clone.find('.activity-log-perspectives__btn[data-perspective="' + activePersp + '"]').addClass('active');
            }
            $controls.prepend($clone);
          }
        }

        // If no perspectives are present, hide the filter toggle button and show the
        // filter selectors directly (no need for a toggle when perspectives are absent).
        if (!$controls.find('.activity-log-perspectives--injected').length) {
          $controls.find('.sublist-filter-toggle').addClass('hidden');
          $controls.find('.sublist-filter-selectors').removeClass('hidden');
        }
      })
      .addClass('formatted-perspectives');
  },

  reorder_sub_list_columns: function (block) {
    var $outer = block.parents('.reorder-sublist-columns');
    if ($outer.length === 0) {
      const $inner = block.find('.reorder-sublist-columns');
      if ($inner.length === 0) return;
      $outer = $inner;
    }

    // Process each reorder-sublist-columns container individually to avoid
    // moving columns between different containers (fixes issue #857)
    $outer.each(function () {
      const $container = $(this);
      window.setTimeout(function () {
        var heights = [];
        var cols = $container.find('.sublist-column');
        if (cols.length === 0) return;

        cols.each(function () {
          var h = $(this).height();
          if ($(this).find('[data-sub-item]').length === 0) {
            // No items in the column
            h = 0;
          }
          heights.push([$(this), h]);
        });

        heights.sort(function (a, b) {
          return b[1] - a[1]
        });

        var prev = null;
        for (var key in heights) {
          if (!heights.hasOwnProperty(key)) continue;

          // Use the jQuery element directly instead of looking up by ID
          // This prevents selecting wrong elements when duplicate IDs exist
          var $col = heights[key][0];
          if (prev) {
            prev.after($col);
          }
          prev = $col;
        }
      }, 200)
    });

  },

  setup_contact_field_mask: function (block) {
    var check_rec = function (rec_type, input) {
      if (typeof rec_type == 'string') {
        var val = rec_type;
        var no_rec_type = true;
      } else {
        var val = rec_type.val();
        input = block.find('input[data-attr-name="data"]');
      }

      if (val === 'phone') {
        input
          .mask('(000)000-0000 nn', {
            translation: { 0: { pattern: /\d/ }, n: { pattern: /.*/, recursive: true, optional: true } },
          })
          .attr('type', 'text');
      } else if (val === 'email') {
        input.unmask().attr('type', 'email');
      } else input.unmask().attr('type', 'text');

      if (!no_rec_type) {
        var data_label = _fpa.utils.translate(val, 'field_labels');
        data_label = data_label ? _fpa.utils.capitalize(data_label) : 'Data';

        input.parent().find('label').not('.radio-label').html(data_label);
      }
    };

    var e = block.find('.rec_type_has_phone, .rec_type_has_email').change(function () {
      check_rec($(this));
    });

    check_rec(e);

    block.find('.is_phone').each(function () {
      check_rec('phone', $(this));
    });

    block.find('.is_email').each(function () {
      check_rec('email', $(this));
    });
  },

  setup_textarea_autogrow: function (block) {
    block.find('textarea').each(function () {
      var textarea = $(this)[0];
      textarea.style.resize = 'none';
      textarea.style.boxSizing = 'content-box';

      const $td = $(this).parent('td');
      if ($td.length) {
        const h = $td.height();
        $(this).css({ minHeight: `${h}px` });
      }

      $(this).on('click focus', function () {
        if ($(this).hasClass('done-auto-grow')) return;

        $(this).addClass('done-auto-grow');
        var growingTextarea = new Autogrow(textarea);
        growingTextarea.autogrowFn();
      }).on('blur', function () {
        $(this).removeClass('done-auto-grow');
      });
    });

    setTimeout(function () {
      var notes = block.find(
        '.notes-block .list-group-item strong, .notes-block  .panel-body, .al-shrinkable > ul.list-group'
      );
      _fpa.utils.make_readable_notes_expandable(notes, 100, _fpa.form_utils.resize_children);
    }, 10);
  },

  setup_textarea_editor: function (block) {
    _fpa.custom_editor.setup(block);
  },

  // Initialize CodeMirror editors for textareas marked with class 'code-editor'
  // (e.g. YAML/JSON edit fields - see common_templates/edit_fields/_column_type_jsonb.html.erb
  // and _name_starts_with_yaml_object.html.erb). Without this, those fields render as plain
  // textareas, since the main app does not otherwise load or initialize CodeMirror (unlike
  // the admin panel - see admin/all/admin_edit_form.js#setup_codemirror_editors, which this
  // mirrors).
  setup_codemirror_editors: function (block) {
    block.find('.code-editor').not('.code-editor-formatted').each(function () {
      var code_el = $(this).get(0);
      var mode = $(this).attr('data-code-editor-type');
      if (!mode) mode = 'yaml';

      var cm = CodeMirror.fromTextArea(code_el, {
        lineNumbers: true,
        mode: mode,
        foldGutter: true,
        gutters: ["CodeMirror-linenumbers", "CodeMirror-foldgutter"],
        extraKeys: {
          Tab: function (cm) { cm.execCommand("indentMore") },
          "Shift-Tab": function (cm) { cm.execCommand("indentLess") }
        }
      });
      var cme = cm.getWrapperElement();
      cme.style.width = '100%';
      cme.style.height = '100%';
      code_el.CodeMirror = cm;
      cm.refresh();
    }).addClass('code-editor-formatted');
  },

  setup_filestore: function (block) {
    block
      .find('.browse-container')
      .not('.nfs-store-setup')
      .each(function () {
        var inblock = $(this);

        // Setup secure-view for the block
        var usv = $(this).attr('data-container-use-secure-view');
        if (!(usv == null || usv == '' || usv == 'false' || usv == 'download_files')) {
          var acts = {};
          var usvitems = usv.split(',');
          for (var k in usvitems) {
            acts[usvitems[k]] = true;
          }

          var spa = null;
          if (usvitems.indexOf('view_files_as_image') >= 0) spa = 'png';
          else if (usvitems.indexOf('view_files_as_html') >= 0) spa = 'html';

          var fn = $(this).html();

          _fpa.secure_view.setup_links($(this), 'a.browse-icon', {
            allow_actions: acts,
            set_preview_as: spa,
            attr_for_filename: 'title',
            link_type: 'icon',
          });
          _fpa.secure_view.setup_links($(this), 'a.browse-filename', { allow_actions: acts, set_preview_as: spa });
          _fpa.secure_view.setup_links($(this), 'a.browse-entry-classifications', {
            allow_actions: acts,
            set_preview_as: spa,
            link_type: 'classifications',
          });
        }
        if (usv == null || usv == '' || usv == 'false') {
          $(this)
            .find('a.browse-filename, a.browse-icon, a.browse-entry-classifications')
            .on('click', function (ev) {
              ev.preventDefault();
            });
        }

        window.setTimeout(function () {
          inblock.find('.refresh-container-list').click();
          (inblock.nfs_store_uploader = _nfs_store.uploader)(inblock);
        }, 10);
      })
      .addClass('nfs-store-setup');
    // Initialize the nfs_store browser and uploader
  },

  setup_e_signature: function (block, force) {
    _fpa.e_signature.setup(block, force);
  },

  setup_error_clear: function (block) {
    block.on('change', '.has-error .form-control', function () {
      var p = $(this).parent();
      p.removeClass('has-error');
      p.find('.error-help').remove();
    });
  },

  resize_children: function (block, doNow) {
    var doResize = function () {
      var curr_top = -1;
      var maxh = -1;

      var ob = block.parents('.resize-children').parent();
      if (ob.length > 0) {
        block = ob;
      }

      block.find('.resize-children').each(function () {
        $(this)
          .find('ul.list-group')
          .each(function () {
            if ($(this).parents('ul.list-group').length == 0) {
              var cs = $(this).first();
              cs.parent().css({ minHeight: '1px' });
            }
          });

        // Set the column width classes based on the content
        $(this)
          .find('.common-template-item, .new-block')
          .not('.resized-width, .model-reference-new-block')
          .each(function () {
            var me = $(this);
            var dc = $(this).parents('.dynamic-container');
            if (dc.length > 0) me = dc;

            var has_dialog = me.find('.in-form-dialog').length > 0;
            var has_e_sign = me.find('#e_signature_document').length > 0;
            var cap_items = me.find('.list-group-item.caption-before, .list-group-item.dialog-before');
            if (!has_e_sign && cap_items.length == 0) return;
            var visible_cap = cap_items.filter(':visible');
            if (visible_cap && visible_cap.length > 0) {
              var cap_height =
                visible_cap.last().position().top +
                visible_cap.last().outerHeight() -
                visible_cap.first().position().top;
            } else {
              cap_height = 0;
            }

            if (cap_height > 800 || has_dialog || has_e_sign) {
              var c = _fpa.layout.item_blocks.regular;
              var max_h = 0;
              cap_items.each(function () {
                var curr_h = $(this).height();
                if (curr_h > max_h) max_h = curr_h;
              });
              if (max_h > 60 || has_dialog || has_e_sign) {
                if (has_e_sign) {
                  c = _fpa.layout.item_blocks.e_signature;
                } else {
                  c = _fpa.layout.item_blocks.wide;
                }
                me.first().removeClass(_fpa.layout.item_blocks.regular);
                me.addClass(c).addClass('resized-width');
                _fpa.form_utils.resize_labels(me, null, true);
              } else {
                if (me.hasClass('new-block')) {
                  me.first().removeClass(_fpa.layout.item_blocks.wide);
                  me.first().removeClass(_fpa.layout.item_blocks.e_signature);
                  me.addClass(_fpa.layout.item_blocks.regular);
                }
              }
            }
          });
      });

      block.find('.resize-children').each(function () {
        // run through all the candidate items
        var cs = $(this).find('ul.list-group');
        cs.each(function () {
          if ($(this).parents('ul.list-group').length > 0) return;
          var el = $(this).parent();

          // attempt to resize row by row if there is overflow
          // so, if the top of this item is lower, resize the height of
          // the recent items that are marked ready to resize,
          // then reset the maxh variable to start again.
          if (el.offset().top > curr_top) {
            if (maxh > 1) var inc = 0;
            // to resize the items go through each
            // add a small increment to each item, to ensure that subpixel issues
            // don't lead to errors
            block.find('.ready-to-resize').each(function () {
              $(this)
                .removeClass('ready-to-resize')
                .css({ minHeight: maxh + inc });
              inc++;
            });
            maxh = 1;
            curr_top = el.offset().top;
          }

          // get the height of this item and see if it is larger
          // also set a class ready-to-resize that keeps this group of items
          // together when resizing just a row
          var h = el.addClass('ready-to-resize').height();
          if (h > maxh) maxh = h;
        });
        // finally, handle the remaining items
        if (maxh > 1) block.find('.ready-to-resize').removeClass('ready-to-resize').css({ minHeight: maxh });
      });
    };

    if (doNow) {
      doResize();
    } else {
      window.setTimeout(function () {
        doResize();
      }, 100);
    }
  },

  // If all children are not visible, add a class that allows this block to be hidden or styled
  hide_empty_blocks: function (block) {
    block.find('.hide-if-children-invisible').each(function () {
      if ($(this).find(':visible').length == 0) {
        $(this).addClass('all-children-invisible');
        $(this).removeClass('some-children-visible');
      } else {
        $(this).removeClass('all-children-invisible');
        $(this).addClass('some-children-visible');
      }
    });
  },

  // Set the Rails authenticity token from the meta element. If no block is specified
  // set any hidden field item with class "set-auth-token" on the page. Alternatively,
  // specify a Jquery block, for example to allow a form that is being dynamically generated
  // but has not yet been attached to the DOM to be set up.
  set_auth_tokens: function (block) {
    block = block || $('body');
    var csrf_token = $('head meta[name="csrf-token"]').attr('content');
    block.find('input.set-auth-token[type="hidden"]').val(csrf_token);
  },

  set_image_classes: function (block) {
    block
      .find('img')
      .on('error', function () {
        $(this).addClass('broken-image').removeClass('image-to-load');
      })
      .on('load', function () {
        $(this).addClass('loaded-image').removeClass('image-to-load');
      })
      .addClass('image-to-load');
  },

  // Check for changes and handle prompt to save
  setup_change_handling: function (block) {
    block.find('input, select, textarea').not('.setup-change-handling, [type="file"]').on('keypress change', function () {
      $(this).addClass('field-was-changed');
    }).addClass('setup-change-handling');
  },

  // Run through all the general formatters for a new block to show nicely
  format_block: function (block) {
    if (!block) {
      console.log('format_block was provided no block.');
      block = $(document);
    }

    // If the block has a class list-group we have gone one level too deep.
    // Go up to the parent to allow all the following formatters to work
    if (block.hasClass('list-group')) {
      block = block.parent();
    }

    // add an indicator that lengthy formatting is happening
    if (block.hasClass('formatting-block')) return;
    block.addClass('formatting-block');

    _fpa.form_utils.setup_chosen(block);
    _fpa.form_utils.setup_has_value_inputs(block);
    _fpa.form_utils.organize_common_templates(block);
    _fpa.form_utils.resize_labels(block);
    _fpa.form_utils.filtered_selector(block);
    _fpa.form_utils.setup_tablesorter(block);
    _fpa.form_utils.setup_bootstrap_items(block);
    _fpa.form_utils.setup_data_toggles(block);
    _fpa.form_utils.setup_extra_actions(block);
    _fpa.form_utils.setup_dialog_before_buttons(block);
    _fpa.form_utils.setup_datepickers(block);
    _fpa.form_utils.mask_inputs(block);
    _fpa.form_utils.setup_textarea_autogrow(block);
    _fpa.form_utils.setup_textarea_editor(block);
    _fpa.form_utils.setup_codemirror_editors(block);
    _fpa.form_utils.setup_contact_field_mask(block);
    _fpa.form_utils.setup_filestore(block);
    _fpa.form_utils.setup_e_signature(block);
    _fpa.form_utils.hide_empty_blocks(block);
    _fpa.form_utils.setup_open_tab_before_requests(block);
    // Not currently used or tested.
    // _fpa.form_utils.setup_form_filtered_select(block);

    _fpa.form_utils.setup_error_clear(block);
    _fpa.form_utils.resize_children(block);
    _fpa.form_utils.setup_sub_lists(block);
    _fpa.form_utils.reorder_sub_list_columns(block);
    _fpa.form_utils.apply_view_handlers(block);
    _fpa.form_utils.setup_secure_view_links(block);

    // Set up all the form authenticity tokens on the page, even those outside the specified block.
    _fpa.form_utils.set_auth_tokens();

    _fpa.form_utils.set_image_classes(block);
    _fpa.form_utils.setup_big_select_fields(block);
    _fpa.form_utils.setup_select_filtering(block);
    _fpa.form_utils.setup_select_as_radio_buttons(block);
    _fpa.form_utils.setup_change_handling(block);

    block.removeClass('formatting-block');
  },
};

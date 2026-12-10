// Purpose: verify that report edit rows with code editor fields load CodeMirror on demand, and set up each editor,
// only when needed. Rows without code editor fields must not load CodeMirror. Also verify that edited JSON and
// boolean cells retain their configured YAML and checkbox presentation.
describe('report code editors', function () {
  var savedCodeMirror;
  var $row;

  beforeEach(function () {
    savedCodeMirror = window.CodeMirror;
    window.CodeMirror = undefined;
    _fpa.status = _fpa.status || {};
    _fpa.status.codemirror_load = null;
  });

  afterEach(function () {
    window.CodeMirror = savedCodeMirror;
    if ($row) $row.closest('table').remove();
    $row = null;
    $('link[href="/assets/codemirror_sql.css"]').remove();
  });

  function buildEditRow(withEditor) {
    var editor = withEditor ? '<textarea class="code-editor code-editor-yaml" data-code-editor-type="yaml"></textarea>' : '';
    $row = $(
      '<table><tr class="report-item-edit" data-codemirror-js="/assets/codemirror_sql.js" ' +
      'data-codemirror-css="/assets/codemirror_sql.css"><td>' + editor + '<input type="text"></td></tr></table>'
    ).appendTo(document.body).find('tr.report-item-edit');
    return $row;
  }

  function fakeCodeMirror() {
    return {
      setSize: jasmine.createSpy('setSize'),
      refresh: jasmine.createSpy('refresh')
    };
  }

  it('does nothing when the row has no code editor fields', function () {
    spyOn($, 'ajax');
    buildEditRow(false);

    _fpa.postprocessors_reports.setup_code_editors($row);

    expect($.ajax).not.toHaveBeenCalled();
  });

  it('loads the stylesheet and bundle, then initialises each editor in the row', function () {
    var cm = fakeCodeMirror();
    var fromTextArea = jasmine.createSpy('fromTextArea').and.returnValue(cm);

    spyOn($, 'ajax').and.callFake(function () {
      window.CodeMirror = { fromTextArea: fromTextArea };
      return $.Deferred().resolve().promise();
    });

    buildEditRow(true);
    _fpa.postprocessors_reports.setup_code_editors($row);

    expect($.ajax).toHaveBeenCalledWith({ url: '/assets/codemirror_sql.js', dataType: 'script', cache: true });
    expect($('link[href="/assets/codemirror_sql.css"]').length).toBe(1);
    expect(fromTextArea).toHaveBeenCalledWith($row.find('textarea')[0], jasmine.objectContaining({ mode: 'yaml' }));
    expect(cm.setSize).toHaveBeenCalled();
    expect($row.find('textarea').hasClass('code-editor-formatted')).toBe(true);
  });

  it('does not load CodeMirror again when it is already available', function () {
    var cm = fakeCodeMirror();
    window.CodeMirror = { fromTextArea: jasmine.createSpy('fromTextArea').and.returnValue(cm) };
    spyOn($, 'ajax');

    buildEditRow(true);
    _fpa.postprocessors_reports.setup_code_editors($row);

    expect($.ajax).not.toHaveBeenCalled();
    expect(window.CodeMirror.fromTextArea).toHaveBeenCalled();
  });

  it('initialises YAML result textareas as read-only CodeMirror editors', function () {
    var cm = fakeCodeMirror();
    var fromTextArea = jasmine.createSpy('fromTextArea').and.returnValue(cm);
    window.CodeMirror = { fromTextArea: fromTextArea };
    $row = $('<table><tr><td><div class="report-yaml">' +
      '<textarea class="report-yaml__editor" data-read-only="true"></textarea>' +
      '</div></td></tr></table>').appendTo(document.body).find('tr');

    _fpa.postprocessors_reports.setup_code_editors($row);

    expect(fromTextArea).toHaveBeenCalledWith(
      $row.find('textarea')[0],
      jasmine.objectContaining({ mode: 'yaml', readOnly: true })
    );
  });

  it('leaves the editors as plain text areas and warns when CodeMirror fails to load', function () {
    spyOn($, 'ajax').and.returnValue($.Deferred().reject().promise());
    spyOn(console, 'warn');

    buildEditRow(true);
    _fpa.postprocessors_reports.setup_code_editors($row);

    expect(console.warn).toHaveBeenCalled();
    expect($row.find('textarea').hasClass('code-editor-formatted')).toBe(false);
    expect(_fpa.status.codemirror_load).toBeNull();
  });

  it('does not initialise an editor whose row was removed while CodeMirror was loading', function () {
    var loading = $.Deferred();
    var fromTextArea = jasmine.createSpy('fromTextArea');
    spyOn($, 'ajax').and.returnValue(loading.promise());

    buildEditRow(true);
    _fpa.postprocessors_reports.setup_code_editors($row);
    $row.closest('table').remove();

    window.CodeMirror = { fromTextArea: fromTextArea };
    loading.resolve();

    expect(fromTextArea).not.toHaveBeenCalled();
  });

  describe('edited report rows', function () {
    var $table;

    beforeEach(function () {
      jasmine.clock().install();
      spyOn(_fpa.postprocessors_reports, 'report_format_result_cells');
      spyOn(_fpa.postprocessors_reports, 'setup_code_editors');
      spyOn(_fpa.form_utils, 'setup_secure_view_links');

      $table = $('<table><thead><tr>' +
        '<th class="table-header" data-col-name="metadata"></th>' +
        '<th class="table-header" data-col-name="enabled"></th>' +
        '</tr></thead><tbody><tr id="report-item-7">' +
        '<td data-col-type="metadata" data-col-var-type="Hash"></td>' +
        '<td data-col-type="enabled" data-col-var-type="TrueClass"></td>' +
        '</tr></tbody></table>').appendTo(document.body);
    });

    afterEach(function () {
      jasmine.clock().uninstall();
      $table.remove();
    });

    it('shows server-rendered YAML cell HTML and sets up its editor after the row is updated', function () {
      _fpa.postprocessors_reports.edit_report_result($table, {
        report_item: { id: 7, metadata: { unsafe: '<b>bold</b>' } },
        json_fields: ['metadata'],
        cell_html: { metadata: '<div class="report-yaml"><textarea class="report-yaml__editor"></textarea></div>' }
      });

      expect($('#report-item-7 td[data-col-type="metadata"] .report-yaml__editor').length).toBe(1);
      jasmine.clock().tick(50);
      expect(_fpa.postprocessors_reports.setup_code_editors).toHaveBeenCalledWith($('#report-item-7'));
    });

    it('shows server-rendered checkbox cell HTML for a boolean field', function () {
      _fpa.postprocessors_reports.edit_report_result($table, {
        report_item: { id: 7, enabled: true },
        json_fields: [],
        cell_html: { enabled: '<div class="report-cb-inner"><span class="glyphicon glyphicon-check report-val-checked"></span></div>' }
      });

      expect($('#report-item-7 td[data-col-type="enabled"] .report-val-checked').length).toBe(1);
    });

    it('renders columns without cell HTML as before, when other columns have server-rendered cells', function () {
      _fpa.postprocessors_reports.edit_report_result($table, {
        report_item: { id: 7, metadata: { name: 'value' }, enabled: true },
        json_fields: ['metadata'],
        cell_html: { metadata: '<div class="report-yaml"><textarea class="report-yaml__editor"></textarea></div>' }
      });

      expect($('#report-item-7 td[data-col-type="metadata"] .report-yaml__editor').length).toBe(1);
      expect($('#report-item-7 td[data-col-type="enabled"] .report-cb-inner').length).toBe(0);
      expect($('#report-item-7 td[data-col-type="enabled"]').html()).not.toBe('');
    });

    it('keeps JSON as escaped JSON text, never inserted as HTML, when no cell HTML is sent', function () {
      _fpa.postprocessors_reports.edit_report_result($table, {
        report_item: { id: 7, metadata: { name: '<b>value</b>' } },
        json_fields: ['metadata'],
        cell_html: {}
      });

      var $cell = $('#report-item-7 td[data-col-type="metadata"]');
      expect($cell.find('b').length).toBe(0);
      expect(JSON.parse($cell.text())).toEqual({ name: '<b>value</b>' });
    });

    it('keeps JSON scalar values as escaped text rather than YAML editors', function () {
      _fpa.postprocessors_reports.edit_report_result($table, {
        report_item: { id: 7, metadata: 5 },
        json_fields: ['metadata'],
        cell_html: {}
      });

      var $cell = $('#report-item-7 td[data-col-type="metadata"]');
      expect($cell.find('.report-yaml__editor').length).toBe(0);
      expect($cell.text()).toBe('5');
    });
  });
});

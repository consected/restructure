// Purpose: verify that report edit rows with code editor fields load CodeMirror on demand, and set up each editor,
// only when needed. Rows without code editor fields must not load CodeMirror.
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
});

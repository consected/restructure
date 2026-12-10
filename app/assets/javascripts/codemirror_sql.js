// CodeMirror with the SQL and YAML modes, for pages that use the application layout. SQL is shown read-only
// (for example, view definitions on the reference data tables tab). YAML is used by code editor fields in report
// edit forms, which load this bundle on demand (see setup_code_editors in _fpa_ajax_processors_reports.js).
// Admin pages already load CodeMirror through admin_index.js.
//= require codemirror/lib/codemirror
//= require codemirror/mode/sql/sql
//= require codemirror/mode/yaml/yaml

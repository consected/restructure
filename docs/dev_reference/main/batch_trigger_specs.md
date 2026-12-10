# Specs for Batch Triggers

The batch trigger pattern files in `app/models/admin/defs` (`extra_options_batch_trigger_pattern_*_defs.yaml`) are the same configurations documented in [batch_trigger](../../admin_reference/general/batch_trigger.md). Specs load them to check that they parse without configuration errors.

Load a pattern file into a dynamic model with `update!`, then read the parsed configuration through the same helper the specs use:

```ruby
dm.update!(options: File.read(Rails.root.join('app/models/admin/defs/extra_options_batch_trigger_pattern_1_standard_table_defs.yaml')), current_admin: admin)
config = dm.option_configs(force: true).first
expect(dm.configurations.config_errors).to be_empty
expect(config.batch_trigger.config_errors).to be_empty
```

- `spec/models/option_configs/extra_option_configs/batch_trigger_spec.rb` checks each pattern file for configuration errors and warnings, using `config_for` from `ExtraOptionConfigsSupport`.
- `spec/models/save_triggers/run_batch_trigger_spec.rb` runs a batch trigger from a `run_batch_trigger` save trigger and checks the records that were processed.
- To check a schedule without waiting for it, stub `RecurringBatchTask.schedule_task`, as in `spec/models/admin/app_type_import_batch_trigger_once_spec.rb`.

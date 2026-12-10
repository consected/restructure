# `_configurations`
## Runtime and Structural Configurations

Control how the definition behaves at runtime: versioning, secondary keys, view SQL, migration prevention, batch triggers, uniqueness, master record handling, and more.

`foreign_key_through_external_id` is what gives a definition without a `master_id` column a
master record scope. See [record scoping](scoping.md) for what that affects.

The `batch_trigger` setting here is only the schedule for a batch. The tasks run for each record are set in `batch_trigger: on_record:` under `default:` (or an activity log's options). See [batch triggers](batch_trigger.md) for how the two fit together, with patterns for standard tables and `view_sql`.

```yaml
!defs(extra_options_top_level_configurations_defs.yaml)
```

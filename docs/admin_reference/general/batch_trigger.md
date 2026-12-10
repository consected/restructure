# `batch_trigger`

## Overview

A batch trigger runs a list of trigger tasks against every record in a dynamic model or activity log. A batch starts on a schedule, when a [run_batch_trigger](save_trigger_run_batch_trigger.md) save trigger asks for it, or when an admin uses **run batch now** in the admin panel. A scheduled batch needs two parts, both configured in the same definition:

1. **The schedule** - `batch_trigger:` under [`_configurations`](configurations.md). See the Schedule section below.
2. **The task list** - `batch_trigger: on_record:` under `default:`, or in an activity log type's options. It uses the same trigger task types as [save_trigger](save_trigger.md), run once for each record.

The two parts are independent:

- A schedule with no task list runs on time, visits each record, and does nothing.
- A task list with no schedule is never run automatically. It runs only when [run_batch_trigger](save_trigger_run_batch_trigger.md) calls it, or when an admin uses **run batch now**. **Run batch now** requires a `_configurations: batch_trigger:` entry, for example `limit: 100`.

## Schedule

Set the schedule under `batch_trigger:` in `_configurations`:

- `frequency`: `once`, or a positive duration such as `1 hour`, `30 days` or `1 week`. Week-based durations such as `2 weeks` are supported. With `once`, the batch runs ten seconds after the definition is saved, unless `run_at` is set.
- `run_at`: the time, or list of times, to run at. For weekly schedules, pair it with a weekday, for example `monday 8:00am` with `1 week`.
- `limit`: the maximum number of records processed in each batch. When `if:` is set, `limit` counts only the records that match it.
- `if`: conditions that choose which records qualify.
- `user` and `app_type`: which user runs the tasks (see below).

The batch is not scheduled, and a configuration error is shown in the admin UI, when:

- `frequency` is not `once` or a positive duration;
- `run_at` is set without a `frequency`; or
- `run_at` cannot be read as a time.

With `once`, a time of day on its own (such as `6:00pm`) is accepted and means today at that time. Give a full date and time, such as `2026-05-01 02:00`, to schedule a specific run. If that time has already passed, the batch runs immediately.

With neither `frequency` nor `run_at`, the scheduled job is removed when the definition is saved.

### Which user runs the tasks

1. If `user` is set, that user runs the tasks. If `app_type` is also set, the user's app type is changed to it.
2. Otherwise, if `app_type` is set, the batch user for that app type runs them.
3. Otherwise, each record's tasks run as the record's own `user`. A table with no `user_id` column (`no_user_id: true`) has no record user, so set `user` or `app_type`.

## Task list

`batch_trigger` must be a hash. Its `on_record` key is the list of trigger tasks run for each record. `on_record` must be either:

- a single trigger hash, or
- an array of trigger hashes.

Trigger action names and trigger-specific keys are validated using the same per-type rules as `save_trigger`.

## Substitutions in Batch Tasks

Each task runs against the current record in the batch. Three forms read its fields:

| Form | Where | Meaning |
| --- | --- | --- |
| `this: { field_name: value }` | `if:` conditions | Matches records where the field has that value |
| `{this: field_name}` | `with:` values | The current record's field value, as a raw value (use for non-text values) |
| `{{field_name}}` | Text in `with:` strings and `message:` values | The field's value, inserted as text |

In `with:`, keyword values such as `now()`, `today()`, `id` and `current_user` are computed, and duration strings such as `1 day` become a date. A string containing `{{` is substituted with field values. Any other string, such as `processed`, is set literally. See [substitutions](substitutions.md) and [scoping](scoping.md) for the full list.

## Pattern 1: Standard table with `update_this`

Use a dynamic model or activity log backed by an ordinary table, so each record can be updated with [update_this](save_trigger_update_this.md). Each entry under `update_this:` needs a name (`mark_processed` below) and a `with:` mapping of fields to new values.

The example runs daily at 2am, processes up to 100 records whose `status` is `pending`, and marks each one as `processed` with the current time. Records already processed are skipped by later runs.

```yaml
!defs(extra_options_batch_trigger_pattern_1_standard_table_defs.yaml)
```

## Pattern 2: `view_sql` for complex record selection

`view_sql` turns the dynamic model into a database view. Use it when the records to process need a query that a standard table cannot express, such as joins or subqueries. The view:

- selects the records that can be in the batch, since only rows the query returns are processed;
- presents the fields that `if:` conditions and task substitutions use.

The example includes `id` and `master_id` columns, so that each record can be identified and linked to its master record (see [scoping](scoping.md)).

The example below selects players who have a name but no phone contact, runs hourly, processes up to 50 matching records, and logs a message for each one using `{{field_name}}` substitutions. Because `if:` is checked in Ruby against each row read from the view, keep the view's `where` clause selective for large tables.

```yaml
!defs(extra_options_batch_trigger_pattern_2_view_sql_defs.yaml)
```

### Updating view records

A view with joins is not updatable by default, so `update_this` on one of its records fails. Add `view_skip_updates: true` alongside `view_sql` to make the update appear to succeed, so save triggers still run:

```yaml
_configurations:
  view_sql: ...
  view_skip_updates: true
```

The update writes nothing, so values set by `update_this` are discarded. Use `view_skip_updates` only when the save triggers themselves are the point. Changes that must persist belong in a standard table (Pattern 1), or in a task that writes to another table, such as [create_reference](save_trigger_create_reference.md).

## Common mistakes

- **Schedule without a task list**: the batch runs and does nothing. Add `batch_trigger: on_record:` under `default:`.
- **Task list without a schedule**: it never runs automatically. Add a `frequency` under `_configurations: batch_trigger:`, or call it with `run_batch_trigger`.
- **`run_batch_trigger` on a model without a task list**: the save trigger does not check for `batch_trigger: on_record:`, and does not raise an error. The batch completes and nothing is done. Check the target definition's `default:` options.
- **`update_this` on a joined view record fails**: add `view_skip_updates: true`, and remember the values are discarded (see above).

## Reference

```yaml
!defs(extra_options_batch_trigger_defs.yaml)
```

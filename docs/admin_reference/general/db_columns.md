# `_db_columns`
## Database Column Type and Index Overrides

Override the inferred database column type for specific fields, mark them as array-type columns, or add database indexes.

> **Note:** `_db_columns` may be found within the `default:` options in older configurations. Although not recommended, the old configuration will continue to work.

```yaml
!defs(extra_options_top_level_db_columns_defs.yaml)
```

> **Warning:** Avoid `type: json`. PostgreSQL has no equality operator for `json`, and the history trigger
> generated for the table compares the old and new row on every update. Any update to a table with a `json`
> column fails with `could not identify an equality operator for type json`, even if only another column changes.
> Use `type: jsonb` instead. A warning is shown in the definition's configuration notices if `json` is specified.
> Changing an existing column's type to `jsonb` migrates the column the next time the definition is migrated.

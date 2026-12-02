# Filter Previous Results

A report can offer a **filter previous results** option, which limits its results to the master records returned by
the user's previous report run. This allows users to narrow a search step by step, for example by running a search
and then filtering the same people in a different report.

Two SQL tokens enable the option:

- `:filter_previous` - the report SQL is changed automatically to join to the previous results
- `:ids_filter_previous` - the previous master ids are bound to the token, so the report SQL can use them explicitly

## How previous results are stored

- Results are kept per user, not per report or browser session. The same previous results are used by any report that
  offers the option, so a search in one report can be filtered in another.
- Results are replaced by each report run (not using default values) that returns a `master_id` column. They are the
  master records from the user's most recent such run, whichever report was run.
- A filtered run stores its own results, so running a filtered report narrows the set for the next filter.
- A run that does not return a `master_id` column clears the previous ids. The run is still recorded in the user's
  history, which is what enables the checkbox (see below).
- Reports run with default values (for example, auto-run reports) do not change the previous results.
- Filtering is only applied for a user logged in as a user. An admin running a report without a user session has
  `:filter_previous` removed, and `:ids_filter_previous` bound to `NULL`. Neither filters the results.

## The filter option

The **filter previous results** checkbox is shown on the search criteria panel of the report's own page (not an
embedded report) only when both are true:

- the report SQL includes `:filter_previous` or `:ids_filter_previous`
- the user has at least one previous run recorded in their history, for any report. The run does not need to have
  returned any master ids.

When the checkbox is not ticked, the SQL runs without filtering. When it is ticked, the results depend on the previous
run and on the token used:

| Previous run | `:filter_previous` | `:ids_filter_previous` |
|---|---|---|
| Returned master ids | only those masters | only those masters |
| Returned no masters | no rows | no rows |
| Had no `master_id` column | not filtered (all rows) | no rows |


## Using `:filter_previous`

Place `:filter_previous` directly after the table or subquery that has a `master_id` column, and before any `where`
clause. When the checkbox is ticked, the token is replaced with an inner join to the previous master ids, joined using
`master_id`. When the checkbox is not ticked, the token is removed.

```sql
select rec.master_id, rec.name
from my_table rec
:filter_previous
order by rec.name
```

## Using `:ids_filter_previous`

`:ids_filter_previous` is not replaced by SQL. Instead, its value is bound to the report's query:

- when the checkbox is ticked, the value is the list of previous master ids, such as `11,13`
- when the checkbox is ticked and there are no previous master ids, the value matches no master, so no rows are returned
- when the checkbox is not ticked, or there is no user logged in, the value is `NULL`

A report that only uses `in (:ids_filter_previous)` returns no rows when the checkbox is not ticked, because `NULL`
matches nothing. Use this form when the report should only return rows from the previous results.

```sql
select rec.master_id, rec.name
from my_table rec
where rec.master_id in (:ids_filter_previous)
order by rec.name
```

### Returning all results unless ticked

To return all results when the checkbox is not ticked, add an `is null` check on the placeholder:

```sql
select rec.master_id, rec.name
from my_table rec
where (:ids_filter_previous) is null
  or rec.master_id in (:ids_filter_previous)
order by rec.name
```

- When not ticked, the value is `NULL`, so `(NULL) is null` is true and all rows are returned.
- When ticked, the value is a list such as `11,13`, so the `is null` check is false and only the rows in the previous
  results are returned.
- When ticked and the previous results are empty, the value is a placeholder that no master has, so the `is null` check
  is false and no rows are returned.

## Auto-run reports

An auto-run report (`auto: true`) runs with default values, so the checkbox is never applied. A report that uses either
token and is set to auto-run is flagged with a warning on the app type's configuration notices page. Saving is not
blocked, so the report can still be edited, but the warning should be resolved:

- `:filter_previous` causes the report to fail to run.
- `:ids_filter_previous` returns no rows, unless it is written with the `is null` check described above.

Remove the tokens, or set the report to `auto: false`, to clear the warning.

## Notes

- The `:filter_previous` join uses `using(master_id)`, so the table or subquery that the token follows must have a
  `master_id` column.
- With `:filter_previous`, the previous ids are matched against the `masters` table, so a master that no longer exists
  is not returned. `:ids_filter_previous` only compares the values in the report's own SQL, so the report must check
  any table it needs.
- When the previous results are empty, `:ids_filter_previous` is bound to the reserved id `-2147483648`, which no master
  created by the sequence has. Do not assign that id to a master: if one existed, `:ids_filter_previous` would return it
  when the checkbox is ticked after an empty previous run.

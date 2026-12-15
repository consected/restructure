# API: Create Master Record with Associated Records

## Overview

The `POST /masters/create.json` endpoint creates a master record and optionally
creates multiple associated records (player contacts, addresses, scantrons,
dynamic models, etc.) in a **single atomic transaction**.

If any associated record fails validation, the entire transaction rolls back —
no master record or associated records are persisted.

## Authentication

All API requests require token authentication via HTTP headers. The app type is
selected by the URL namespace `/app_types/<app type name or id>/`:

| URL prefix                  | Description                          |
|-----------------------------|--------------------------------------|
| `/app_types/<name or id>/`  | App type for the user context        |

| Header | Description |
|--------|-------------|
| `X-User-Email` | Email address of the API user |
| `X-User-Token` | Authentication token for the user |

As a fallback, you can alternatively pass the email and token as query parameters.
This risks leaking sensitive information in URLs and server logs.

`?user_email={{user_email}}&user_token={{user_token}}`

## Request

**Method:** `POST`
**URL:** `/masters/create.json`
**Content-Type:** `application/json`

### JSON Body Structure

```json
{
  "master": {
    "embedded_item": {
      "<attribute>": "<value>"
    },
    "associations": {
      "<association_name>": {
        "0": { "<attribute>": "<value>" },
        "1": { "<attribute>": "<value>" }
      }
    }
  }
}
```

### Parameters

#### `master[embedded_item]`

Attributes for the first `create_master_with` item (typically `player_info`).
This is the primary record created alongside the master, as configured in the
app configuration `create_master_with`.

#### `master[associations]`

A hash of association names to indexed record attribute hashes. Each key must
be a valid `has_many` association on the `Master` model.

Common association names:

| Association Name                   | Description                          |
|------------------------------------|--------------------------------------|
| `player_contacts`                  | Contact information records          |
| `addresses`                        | Address records                      |
| `scantrons`                        | Scantron external identifier records |
| `dynamic_model__<table_name>`      | Dynamic model records                |

Multiple records can be created for any association by using indexed keys
(`"0"`, `"1"`, `"2"`, etc.).

Only attributes listed in the model's `permitted_params` are accepted.
Unpermitted attributes are silently ignored.

## Example

### Request

```bash
curl -XPOST -s \
  -H "Content-Type: application/json" \
  -H "X-User-Email: api-user@example.com" \
  -H "X-User-Token: SECRET_TOKEN" \
  "https://server.example.com/app_types/my-app/masters/create.json" \
  -d '{
    "master": {
      "embedded_item": {
        "first_name": "jane",
        "last_name": "doe",
        "source": "cis"
      },
      "associations": {
        "player_contacts": {
          "0": { "data": "(617)555-0100", "rec_type": "phone", "rank": 10, "source": "cis" },
          "1": { "data": "(617)555-0200", "rec_type": "phone", "rank": 5, "source": "cis" }
        },
        "addresses": {
          "0": { "street": "123 main st", "city": "boston", "state": "ma", "zip": "02101", "rank": 10, "source": "nfl" }
        },
        "scantrons": {
          "0": { "scantron_id": 12345678 }
        }
      }
    }
  }'
```

### Success Response (HTTP 200)

```json
{
  "master": {
    "id": 12345,
    "msid": "...",
    "player_infos": [ { "first_name": "jane", "last_name": "doe", "..." : "..." } ],
    "..."
  }
}
```

### Error Response (HTTP 400)

Returned when any record fails validation. The entire transaction is rolled back.

```json
{
  "message": "Error creating Master Record: Validation failed: Rank can't be blank"
}
```

### Authentication Error Response (HTTP 401)

Returned when `user_email`/`user_token` are supplied but invalid. If no credentials are supplied
at all, this `POST` endpoint instead returns `403 Forbidden` (CSRF protection), since there is no
token to justify bypassing the CSRF check. See
[Authentication failures](README.md#authentication-failures) for the generic error body and the
`X-ReStructure-Error` header sent when credentials were supplied but rejected.

## Access Control

The API user must have:

- **`create_master`** permission
- **Create access** to each association type being created (e.g. `player_contacts`, `addresses`)
- **App configuration** `create_master_with` must include the embedded item type

## Transaction Behavior

All records are created within a single database transaction:

1. Master record is created
2. The `create_master_with` embedded item is created (e.g. `player_info`)
3. Each association in `associations` is iterated; records are created with `create!`
4. If any `create!` raises `ActiveRecord::RecordInvalid`, the transaction rolls back
5. On rollback, the API returns the validation error message with HTTP 400

## Related

- [API Scripts README](../../../app-scripts/api/README.md) — sample API usage scripts
- `MastersController#create` — controller action implementation
- `Master.create_master_record` — model method handling transactional creation
- `Master.create_associated_records` — model method creating association records

# App Type URL Namespaces

Each request selects its app type through a URL namespace: `/app_types/<app type name or id>/<path>`.
This lets several browser tabs, or several servers sharing the `ml_app.users` table, use different apps
at the same time. The `users.app_type_id` column is no longer the "current app" for a request.

## How it works

- `AppTypeNamespaceMiddleware` (`lib/app_type_namespace_middleware.rb`) moves the `/app_types/<x>` prefix
  from `PATH_INFO` to `SCRIPT_NAME` and stores the reference in `env['restructure.app_type_ref']`.
  `routes.rb` is unchanged, and Rails route helpers automatically generate namespaced URLs.
- `AppTypeChange` resolves the app type for the request and sets `User#effective_app_type_id`, an in-memory
  value. `User#app_type_id` and `User#app_type` return it when set, so existing code is unchanged.
- The `users.app_type_id` column is only written by `User#persist_app_type!`, used by the explicit
  `use_app_type` switch (for example the navbar selector). It is used as a hint for the default
  namespace when a request arrives without one.
- Background jobs and in-request writers (for example `User.use_batch_user`) set `effective_app_type_id`
  rather than saving the column.

Set `FPHS_LOG_USER_APP_TYPE_CHANGES=true` to log persisted changes to `users.app_type_id`, including
the user id, old and new values, and up to five application call frames. This diagnostic is disabled
by default.

## Request behavior

| Request | Result |
|---|---|
| Namespaced, app type available | Handled in that app type |
| Namespaced by id (HTML GET) | Redirected to the canonical name form |
| Namespaced, app type invalid or unavailable | HTML: flash and redirect to `/`; JSON: `403` |
| Unprefixed GET | Redirected to `/app_types/<stored or first available app>/<path>` |
| Unprefixed POST/PUT/PATCH/DELETE or JSON | `400 app type namespace required` |
| `use_app_type=` on a UI HTML request | Persisted, then redirected into the namespace (unless `no_redirect`) |
| `use_app_type=` on an API (token) request | Ignored |

Requests that are not app specific are not namespaced and are not enforced. The authoritative
prefixes and path patterns are `AppTypeNamespaceMiddleware::UNSCOPED_ROUTE_PREFIXES` and
`AppTypeNamespaceMiddleware::UNSCOPED_PATH_PATTERNS`. This server-side configuration covers
admin and authentication routes, shared assets and report endpoints, `/app_version` (including
format suffixes), the legacy `/pages/version` route (including format suffixes) for existing
callers, and generated `handlebars-<env>` template bundles.
A request that includes an app namespace before any of these unscoped paths returns `404 Not Found`
directly from the middleware; the prefix is never stripped and the Rails app is not called.
Unprefixed requests to those paths continue to work. A validated namespaced destination is
preserved through sign-in and OTP.

The admin home is `/admin/home`. The root path still redirects signed-in admins there, including
when an admin is also signed in as a user. Admin pages are always unprefixed and use the matching
user's stored `users.app_type_id` as their app context. As a result, the admin panel follows the
last explicit app-type switch rather than the namespace of the user tab that opened it; this
cross-tab effect applies only to admin pages. Admin/user sign-in matching is tracked in #1664.

## Front end

`_fpa_app_paths.js` provides `_fpa.app_paths.app_path(path)`,
`_fpa.app_paths.app_relative_path(path)`, `_fpa.app_paths.current_app_namespace()` and
`_fpa.app_paths.is_unscoped(path)`. Use `_fpa.app_paths.app_path` for any absolute app path built
in JavaScript.
The shared setup partial sends the server's unscoped-path configuration to the browser on both
signed-out and signed-in pages; the JavaScript reads it at call time and does not maintain a
duplicate list. Without the configuration, client paths are treated as app-scoped.
Delegated click/mousedown/contextmenu handlers, render-time form normalisation and an AJAX prefilter
cover content the code does not build (Handlebars templates, page layouts, report links). A Jasmine
guard fails on new unprefixed literal app paths.

### Why the browser rewrites paths

Paths built with Rails route helpers are namespaced on the server, because the middleware makes the
namespace the mount point (`SCRIPT_NAME`). Some content cannot be, so the client rewrites it:

- Handlebars templates are compiled once per definition version and served from
  `/handlebars-<env>/gen-.../`, shared by every app. They contain absolute paths such as
  `href="/masters/{{id}}/trackers"` (about 35 literals under `app/views`), so they cannot carry a
  prefix.
- Configured content, such as report links, page layouts and markdown, is written by administrators
  as plain paths.
- A request that missed the rewrite is not harmless. A plain GET is redirected into the user's
  *stored* app type, which may not be the app of the tab. A non-GET or JSON request is rejected
  with 400.

Measured on a namespaced master search with one master expanded, the page-load pass rewrote 12
attributes: 8 in the page, 3 in the master result and 1 in a dynamic model.

## Links in configuration

Configuration that contains links is written once and shared by every app, tab and session, so it
cannot know which app type it is displayed in. How a link is handled depends on where it is used.

### Links followed in the browser

Absolute paths in markup that the browser renders are rewritten into the current namespace by the
client (`_fpa.app_paths`). The rewrite runs when links are clicked, opened in a new tab, or inserted
into the page, and AJAX URLs are rewritten before the request is sent. These are safe to write as
plain absolute paths (`/masters/12`, `/reports/3?search_attrs[a]=1`). A link that is already
namespaced (`/app_types/<name>/...`) is left alone, and so is any path in the unscoped list
(admin, authentication, static files).

| Configuration | Link setting | Notes |
|---|---|---|
| App configurations | `logo link`, `app home url` | Followed by the server (`pages#home`, `pages#app_home`), which keeps the current namespace for a plain path. To open a **different** app, use the namespaced form `/app_types/<app-type-name>/...`. This opens that app for the tab without changing the saved app. Adding `?use_app_type=<name>` instead persists a switch. |
| App configurations | `help index path` | A path in this app is namespaced by the client. Full URLs (`http...`) are used as they are. |
| Page layouts | navigation `links:` `url:` | Rendered as a link and rewritten when clicked. Use `/app_types/<name>/...` to link to a page in another app. |
| Page layouts | panel or nav `resource_name` | Not a URL. The resource is resolved for the app type of the request, so no change is needed. |
| Page layouts | a cell's `url:` to pull content from | Rendered as `data-url` and loaded by AJAX, so it is rewritten like any other AJAX URL. |
| Reports | `url` and `embedded_block` result columns, markdown links such as `[label](/reports/12?...)` | Rewritten when clicked or when the modal loads. |
| Dynamic models, activity logs, external identifiers | Markdown or HTML in captions, labels and templates | Same client rewrite. |
| External links (admin) | Full URLs to other sites | Not changed. A full URL to this same server is **not** rewritten. Give it the namespaced path instead. |

### Links that are not followed in a browser tab

Nothing rewrites these, because they are built on the server, or are followed by a tool or another
person. They need an explicit namespace to reach the intended app. A plain path on an unprefixed URL
is only redirected into the user's *stored* app, which is the shared state this feature avoids, and a
non-GET request or an API request without a namespace is rejected.

- Public pages (`/info_pages/<template>`, rendered from message templates in the `public` category) do
  not need a namespace. `InfoPagesController` does not resolve an app type and its content is chosen
  by template name, not app type, so a plain `{{base_url}}/info_pages/<template>` link works for
  everyone, signed in or not. For a signed-in user the navigation and app configuration on that page
  come from the user's stored app type, not the URL.
- Message templates and notifications (email, SMS): build links from `{{base_url}}` and include the
  namespace, for example `{{base_url}}/app_types/<app-type-name>/masters/{{master_id}}`.
- API callers, including a REDCap data entry trigger configured by hand: use
  `/app_types/<app-type-name>/...` (see the [API reference](../../api_reference/main/README.md)).
  The REDCap data entry trigger URL shown in the admin panel is already generated with the namespace.
- Bookmarks and links copied from the address bar are namespaced already.
- Links generated by background jobs, such as filestore downloads, are built with the namespace by
  the application.

### Checking configuration

When moving or adding an app, search its configuration for absolute paths to other apps and for
links in message templates. A link to another app should be namespaced. A link to the same app
can stay a plain path.

## Reverse proxy (NGINX) example

The namespace is visible in the original URL, so rules can differ per app type. A client certificate
must be requested at the server level, then enforced per location:

```nginx
server {
  ssl_verify_client optional;
  ssl_client_certificate /etc/nginx/client-ca.pem;

  location /app_types/study-info/ {
    if ($ssl_client_verify != SUCCESS) { return 403; }
    proxy_pass http://restructure;
  }

  location /admin/ {
    proxy_pass http://restructure;
  }

  location / {
    proxy_pass http://restructure;
  }
}
```

Because the UI always uses the namespace for the effective app type, the location rules apply to
the app actually in use. Use the app type name form, which is the canonical URL.
Admin interface URLs are always unprefixed, so NGINX `location /admin` rules now see every admin
URL. Namespaced attempts to reach admin routes return 404 rather than bypassing those rules.

## Emailed and generated links

Links generated outside a request (for example filestore download notifications) use namespaced URLs,
rather than `use_app_type`, so they do not change the user's saved app type.

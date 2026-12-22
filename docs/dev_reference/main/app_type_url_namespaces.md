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
admin and authentication routes, shared assets and report endpoints, `/pages/version` (including
format suffixes), and generated `handlebars-<env>` template bundles.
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

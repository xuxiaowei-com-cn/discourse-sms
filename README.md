<p align="center"><a href="README.md">English</a> | <a href="README-zh.md">中文</a></p>

# discourse-sms

A Discourse plugin that links a verified phone number to a member account through **any**
external SMS provider. The provider contract is intentionally small: one API to send a code and
one API to verify it.

> [!IMPORTANT]
> By default, sending an SMS code requires the official
> [`discourse-captcha`](https://meta.discourse.org/t/discourse-captcha/291383) plugin to be enabled
> and configured with hCaptcha, reCAPTCHA v2, or reCAPTCHA v3. The requirement can be turned off
> with the `sms require captcha` setting, but keeping it enabled is strongly recommended to prevent
> SMS abuse.

## Features

- Bind, verify, and change a phone number from **Preferences → Security**.
- Store only E.164 phone numbers (for example `+8613800138000`).
- One verified phone number per account and one account per phone number.
- Show a masked phone number after verification.
- Configurable country code for members who type a number without `+`.
- Captcha is required by default whenever a verification code is sent, and can be turned off by an administrator.
- Optionally require phone binding before creating topics, replies, personal messages, or chat messages, with group and username exemptions.
- Optionally force unbound members to **Preferences → Security** until they bind a phone number.
- Optionally require phone verification during local registration; registration is refused without a verified phone number.
- Optionally require phone verification for **in-app registration** with a separate switch (`sms_require_phone_on_app_signup`), used by native clients such as the iOS Apple sign-in plugin.
- Optionally disable changing an already bound phone number.
- Rate limits: resend cooldown, sends per account per hour, and sends per phone number per hour.
- Verification challenges with a TTL and a limited number of attempts.
- Optional debug mode: configured usernames or phone numbers skip the SMS provider, with codes written to the log and kept in Redis.
- Provider authentication with a bearer token (or a custom header/scheme).
- Provider success detection through HTTP status or a configurable JSON path.
- Server-side verification only: the provider token is never exposed to the browser.
- Phone bindings, history, and challenge records are retained by default when a member is destroyed or anonymized; `sms_delete_phone_data_on_user_delete` can remove them with the account.
- An append-only phone history records bind, unbind, and verify events.

## Requirements

| Requirement | Details |
| --- | --- |
| Discourse | 3.2 or newer |
| Captcha | The bundled `discourse-captcha` plugin, enabled with a configured provider (required while `sms require captcha` is on, which is the default) |
| SMS service | Two HTTP APIs: send a code and verify a code |
| Ruby / Rails | Provided by Discourse |

## How it works

1. A signed-in member opens **Preferences → Security** and chooses **Link phone number**.
2. The browser renders the configured captcha (unless the requirement is disabled) and sends the
   phone number plus the captcha token to `POST /sms/send_code`.
3. When required, the server verifies the captcha with the provider. It then applies rate limits and
   calls the external **send** API.
4. A verification challenge is stored for that account. The SMS code itself is never stored by
   Discourse, except for debug targets (see [Debug mode](#debug-mode)), whose codes live in Redis.
5. The member enters the code from the SMS. The browser calls `POST /sms/verify_code`.
6. Normally the server calls the external **verify** API; debug targets are checked against Redis
   instead. On success, the phone number is saved as the member's verified binding and the challenge
   is deleted.

The current binding is available at `GET /sms/status` (authenticated) and is also exposed as
`sms_phone_verified` / `sms_phone_masked` on the `current_user` serializer.

### Registration verification

When `sms_require_phone_on_signup` is on, the signup form asks for a phone number before the account
is created:

1. The browser calls `POST /sms/registration/send_code` with the phone number and, when required, a
   captcha token. These endpoints do not require a logged-in user.
2. The server verifies the captcha, applies IP/phone rate limits, calls the external **send** API,
   and stores a challenge keyed by phone number. Sending a code does **not** check whether the phone
   is already bound, so the endpoint cannot be used to enumerate member phone numbers.
3. The browser calls `POST /sms/registration/verify_code`. The server calls the external **verify**
   API first and only then checks whether the phone is already bound to another account. On success it
   returns a one-time `registration_token` and the normalized `phone_number`.
4. The signup request carries `sms_phone` and `sms_registration_token`. `UsersController#create`
   validates the token before creating the account; a missing, expired, or reused token is refused.
5. After the account is created, the binding and the `bind`/`verify` history rows are written.

The token is valid for `sms_registration_token_ttl_minutes` and can be used only once. Both the
password signup form and the email-code signup flow are supported. In the email-code flow the token
is kept in the server session, so the final account-creation request does not need to resend it.
Registration phone verification applies to local signups; in-app registration uses the separate
`sms_require_phone_on_app_signup` switch described below.

### Native app registration endpoints

A native client (for example the iOS app using `discourse-apple-app-login`) has no browser session
and cannot send a CSRF token. In-app registration has its own switch,
`sms_require_phone_on_app_signup`, independent of the local web signup switch
`sms_require_phone_on_signup`. When it is on, the plugin exposes two app-only endpoints that reuse
the registration logic and skip CSRF. They are still protected by Captcha (while
`sms_require_captcha` is on), IP/phone rate limits, and the one-time `registration_token`; do not use
them as a CSRF bypass from a browser.

| Method | Path | Login required | Notes |
|--|--|--|--|
| GET | `/sms/config` | No | Public configuration: `enabled`, `require_captcha`, `captcha_provider`, `captcha_site_key`, `captcha_path`, `default_country_code`, `allowed_phone_prefixes`, `registration_enabled`, `require_phone_on_signup`, `require_phone_on_app_signup`, `resend_interval_seconds`, `code_ttl_minutes`, `max_verification_attempts`, `require_phone_binding`, `force_phone_binding_redirect`. `registration_enabled` reflects `sms_require_phone_on_app_signup`. Never returns the provider token or Captcha secret. |
| GET | `/sms/captcha` | No | Forum-hosted Captcha HTML for the native app WebView. Load this URL (not a local `file://` page) so the hCaptcha / reCAPTCHA site key sees the forum origin. `captcha_path` in `/sms/config` points here. |
| POST | `/sms/app/registration/send_code` | No | Same parameters/response as `/sms/registration/send_code`: `sms_phone`, optional `captcha_token`; returns `{ success, masked_phone, expires_in, resend_after }`. |
| POST | `/sms/app/registration/verify_code` | No | Same as `/sms/registration/verify_code`: `sms_phone`, `sms_code`; returns `{ success, registration_token, phone_number, masked_phone, expires_in }`. |

All four endpoints are anonymous: they require neither a forum login nor a CSRF token. The two
app registration endpoints still require Captcha (when `sms_require_captcha` is on) and the
one-time `registration_token`. The Captcha page must be loaded from `/sms/captcha` on the forum
domain; a `file://` page is rejected by the Captcha provider.

The client passes `phone_number` and `registration_token` to its account-creation endpoint. For
example, `discourse-apple-app-login` validates the token and calls
`DiscourseSms::Registration.complete!` when `/apple-login/register` creates the account.

Error responses keep the standard Discourse `errors` array and add a machine-readable code:

```json
{ "errors": ["..."], "error": "sms.phone_invalid", "error_key": "phone_invalid" }
```

Clients should map `error` (not the localized `errors` text). Keys include `sms.phone_invalid`,
`sms.phone_taken`, `sms.code_invalid`, `sms.code_expired`, `sms.code_not_requested`,
`sms.code_invalid_format`, `sms.too_many_attempts`, `sms.captcha_failed`,
`sms.captcha_unavailable`, `sms.captcha_not_configured`, `sms.provider_unavailable`,
`sms.provider_rejected`, `sms.registration_disabled`, `sms.app_registration_disabled`, and
`sms.rate_limited`.

## Installation

Clone the plugin into your Discourse plugins directory and rebuild as usual:

```sh
cd /var/www/discourse/plugins
git clone https://cnb.cool/xuxiaowei.com.cn/discourse-sms.git discourse-sms
cd /var/www/discourse
bin/rails db:migrate
```

Restart the application and rebuild assets for production (`bin/rails assets:precompile`).

Then, in **Admin → Plugins → discourse-sms**:

1. Enable `sms enabled`.
2. Fill in the send and verify API URLs and the authentication token.
3. Make sure **Captcha** is enabled under **Admin → Settings → Security** (or the Captcha plugin
   settings) and that a provider and its keys are configured. Keep `sms require captcha` enabled.

### Production / Docker asset build

The official `discourse/discourse` image serves precompiled frontend assets and sets
`SKIP_EMBER_CLI_COMPILE=1`. Plugins with frontend code (including this one) are not present in
that prebuilt bundle, so the preferences section will not render until assets are rebuilt once:

```sh
docker exec -it <web-container> bash
cd /var/www/discourse
# Node.js 22 and pnpm must be available in the container
pnpm install --frozen-lockfile
git init
printf "node_modules/\npublic/\ntmp/\nlog/\n" > .git/info/exclude
git add frontend package.json pnpm-lock.yaml
LOAD_PLUGINS=1 DISCOURSE_DOWNLOAD_PRE_BUILT_ASSETS=0 SKIP_EMBER_CLI_COMPILE=0 \
  bundle exec rake assets:precompile
sv restart unicorn
```

Refresh the browser afterwards. Re-run the build after upgrading the base image or changing the
plugin's frontend code.

The repository's Docker Compose command installs Node.js 22.23 from the Aliyun mirror and pnpm
10.28 when they are missing, runs `pnpm install --frozen-lockfile` once per container, and then
builds the plugin assets before `/sbin/boot`.

## Configuration

All settings are under **Admin → Settings → Plugins**.

| Setting | Default | Description |
| --- | --- | --- |
| `sms_enabled` | `false` | Turns the plugin on. |
| `sms_require_captcha` | `true` | Requires a Captcha challenge before sending a code. Strongly recommended. |
| `sms_require_phone_binding` | `false` | Requires a verified phone number before creating topics, replies, personal messages, or chat messages. |
| `sms_force_phone_binding_redirect` | `false` | Forces unbound members to **Preferences → Security**. Enabling it also makes phone binding required. |
| `sms_require_phone_on_signup` | `false` | Requires local registrations to verify a phone number before the account is created. |
| `sms_require_phone_on_app_signup` | `false` | Requires phone verification for in-app registration (native clients such as Apple sign-in). Independent of `sms_require_phone_on_signup`, which controls local web signups. |
| `sms_allow_phone_change` | `true` | Allows members to change an already bound phone number. When off, bound members cannot change it; unbound members can still bind. |
| `sms_delete_phone_data_on_user_delete` | `false` | Deletes bindings, history, and challenge records when a member is destroyed or anonymized. Off by default so the audit trail is retained. |
| `sms_registration_token_ttl_minutes` | `30` | How long the one-time registration token remains valid after phone verification. |
| `sms_skip_phone_binding_groups` | `1\|2` | Groups that can skip the binding requirement. Defaults to admins and moderators. |
| `sms_skip_phone_binding_usernames` | empty | Individual usernames that can skip the binding requirement. Add one username per entry. |
| `sms_send_api_url` | empty | Absolute URL of the send-code API. |
| `sms_verify_api_url` | empty | Absolute URL of the verify-code API. |
| `sms_auth_token` | empty | Token sent with every provider request. Stored as a secret. |
| `sms_auth_header` | `Authorization` | Header used for the token. |
| `sms_auth_scheme` | `Bearer` | Prefix for the token. Leave blank to send the raw token. |
| `sms_request_format` | `json` | `json` or `form` request body encoding. |
| `sms_request_timeout_seconds` | `10` | Per-request timeout. |
| `sms_phone_param` | `phone` | Name of the phone field. |
| `sms_code_param` | `code` | Name of the code field. |
| `sms_user_id_param` | `user_id` | Name of the member ID field in the send request. Leave blank to omit it. |
| `sms_email_param` | `email` | Name of the member email field in the send request. Leave blank to omit it. |
| `sms_purpose` | `bind_phone` | Value of the `purpose` field. Leave blank to omit it. |
| `sms_extra_params` | empty | JSON object merged into every request body. |
| `sms_default_country_code` | `86` | Country code added when a member omits `+`. |
| `sms_allowed_phone_prefixes` | `+86` | Phone prefixes (country codes) that may be registered, added as entries. Empty falls back to the default country code. Also drives the country code selector on phone forms. |
| `sms_webhook_include_phone_number` | `false` | Include the full (unmasked) phone number in user webhook payloads. The masked number is always included. |
| `sms_code_ttl_minutes` | `10` | Challenge lifetime. |
| `sms_resend_interval_seconds` | `60` | Minimum delay between codes for one account. |
| `sms_max_verification_attempts` | `5` | Failed attempts allowed for one challenge. |
| `sms_max_sends_per_hour` | `10` | Hourly sends per account and per phone number. |
| `sms_send_success_json_path` | empty | JSON path that marks a send as successful. |
| `sms_send_success_value` | empty | Expected value at that path. |
| `sms_verify_success_json_path` | empty | JSON path that marks a verification as successful. |
| `sms_verify_success_value` | empty | Expected value at that path. |
| `sms_error_message_json_path` | `message` | JSON path used to read a provider error message. |
| `sms_debug_logging` | `false` | Log provider status codes and durations. |
| `sms_debug_usernames` | empty | Debug only: usernames that skip the SMS provider; generated codes are logged and stored in Redis. |
| `sms_debug_phone_numbers` | empty | Debug only: phone numbers that skip the SMS provider; generated codes are logged and stored in Redis. |

### Debug mode

For development and staging sites, `sms_debug_usernames` and `sms_debug_phone_numbers` add a local
bypass:

- When a configured **username** sends or verifies a code, or the target **phone number** is
  configured, the plugin does not call the external send/verify APIs.
- On send, a random 6-digit code is generated, written to the Rails log at warning level, and stored
  in Redis for `sms_code_ttl_minutes` minutes.
- On verify, the entered code is compared with the Redis value. A matching code is accepted once and
  removed from Redis.

The usual Captcha and rate-limit checks still apply. Registration has no account yet, so only
`sms_debug_phone_numbers` applies there; `sms_debug_usernames` covers signed-in flows. Keep both
lists empty in production.

Example log line:

```
[discourse-sms] debug SMS code for +8613800138000 (user dev): 123456
```

## External API contract

The plugin posts to the configured URLs. By default the body is JSON; set
`sms_request_format` to `form` for `application/x-www-form-urlencoded`.

### Send a code

```http
POST https://sms.example.com/send
Authorization: Bearer <token>
Content-Type: application/json

{
  "user_id": 123,
  "email": "member@example.com",
  "phone": "+8613800138000",
  "purpose": "bind_phone"
}
```

The send request also carries the member's ID and email so the provider can identify the account.
Use `sms_user_id_param` and `sms_email_param` to rename or omit those fields. The verify request only
contains the phone number and code.

During registration no account exists yet, so the registration send request contains only the phone
number and `purpose`; the `user_id` and `email` fields are omitted.

The provider generates the code and delivers it by SMS. In normal mode Discourse does not store the
code, so the same provider must be able to verify it. Debug targets are the exception: their codes
are generated locally and kept in Redis.

### Verify a code

```http
POST https://sms.example.com/verify
Authorization: Bearer <token>
Content-Type: application/json

{
  "phone": "+8613800138000",
  "code": "123456",
  "purpose": "bind_phone"
}
```

### Success detection

- With no success JSON path, any `2xx` response means success.
- If `sms_send_success_json_path` / `sms_verify_success_json_path` is set, the value at that path
  must equal the matching `*_success_value`. If the value setting is blank, any truthy value is
  accepted.
- Paths are dot-separated and may include array indexes, for example `data.valid` or
  `items.0.status`.
- For verification, `400` and `422` are treated as **invalid code**. `429` and `5xx` responses are
  treated as a provider outage. Other `4xx` responses are treated as a configuration problem.
- Error messages can be read from the response with `sms_error_message_json_path`.

Examples:

```json
{ "code": 0 }
```

Use `sms_send_success_json_path = code` and `sms_send_success_value = 0`.

```json
{ "data": { "valid": true } }
```

Use `sms_verify_success_json_path = data.valid` and `sms_verify_success_value = true`.

If your provider expects different field names, change `sms_phone_param`, `sms_code_param`, `sms_user_id_param`, and `sms_email_param`.
Additional fields can be added with `sms_extra_params`, for example:

```json
{ "appId": "123", "signType": "HMAC-SHA256" }
```

## Captcha

`sms_require_captcha` controls whether a captcha is needed before an SMS code is sent. It defaults
to `true`. When it is off, the send endpoint skips captcha verification and the browser does not
render a captcha widget; rate limits still apply.

When the requirement is on, Discourse's captcha support lives in the bundled `discourse-captcha`
plugin. The plugin uses the same settings:

- `discourse_captcha_enabled`
- `discourse_captcha_provider` (`hcaptcha`, `recaptcha_v2`, `recaptcha_v3`)
- the matching site key and secret key
- `recaptcha_v3_score_threshold` for reCAPTCHA v3

The browser renders the widget for hCaptcha/reCAPTCHA v2, or executes reCAPTCHA v3 with the
`signup` action, and sends the resulting token as `captcha_token`. The server verifies the token
with the provider before any SMS request is made. If the requirement is enabled but captcha is
disabled, not configured, or the token is missing/invalid, the send request is rejected.

## Changing a bound phone number

A member cannot replace a bound phone number directly:

1. **Preferences → Security → Change phone number** asks the member to enter the currently bound
   number. A mismatched number is rejected without sending an SMS.
2. A code is sent to the matching current number. After it is verified, the browser switches to the
   new-phone form.
3. A second code is sent to the new number and must be verified to complete the change. Sending this
   code does not check whether the new number is already bound to another account; that check only
   runs after the new code is successfully verified, so the send endpoint cannot be used to
   enumerate member phone numbers.

The current-phone verification is stored in the member's server session and expires after
`sms_code_ttl_minutes`. It is cleared after the new number is saved. The old binding stays active
until the new number is verified.

Set `sms_allow_phone_change` to `false` to disable this flow for bound members. The change button is
hidden, and both send and verify endpoints reject change attempts server-side. Unbound members can
still bind their first phone number.

## Database schema

The plugin adds four tables. Migrations are in
`db/migrate/20261018000000_create_discourse_sms_tables.rb`,
`db/migrate/20261018000001_create_discourse_sms_phone_histories.rb`,
`db/migrate/20261104120000_create_discourse_sms_registration_challenges.rb`, and
`db/migrate/20261105060000_add_ip_and_user_agent_to_discourse_sms_tables.rb`.

### Table roles

| Table | Purpose | Granularity |
| --- | --- | --- |
| `discourse_sms_phone_bindings` | Current verified binding | One row per member |
| `discourse_sms_phone_histories` | Append-only audit trail | Many rows per member |
| `discourse_sms_registration_challenges` | Phone verification during anonymous registration | One row per phone number |
| `discourse_sms_verification_challenges` | Pending verification for signed-in binding or phone change | One row per member |

The tables are complementary: `phone_bindings` is the current state, `phone_histories` is the audit
log, `registration_challenges` covers signup before a user exists, and `verification_challenges`
covers binding or changing a phone after login.

### `discourse_sms_phone_bindings`

One row per member with a verified phone number.

| Column | Type | Notes |
| --- | --- | --- |
| `id` | integer | Primary key. |
| `user_id` | integer | Member ID. Unique index; one binding per account. |
| `phone_number` | string(20) | E.164 number. Unique index; one account per number. |
| `verified_at` | datetime | When the number was verified. |
| `ip_address` | string(45) | IP address of the bind or last change request. |
| `user_agent` | string(500) | User agent of the bind or last change request. |
| `created_at` / `updated_at` | datetime | Rails timestamps. |

### `discourse_sms_verification_challenges`

One active challenge per member, replaced when a new code is requested.

| Column | Type | Notes |
| --- | --- | --- |
| `id` | integer | Primary key. |
| `user_id` | integer | Member ID. Unique index; one challenge per account. |
| `phone_number` | string(20) | Phone number the code was sent to. |
| `sent_at` | datetime | When the code was requested. |
| `expires_at` | datetime | Challenge expiry. Indexed. |
| `attempts` | integer | Failed verification attempts, default `0`. |
| `ip_address` | string(45) | IP address that requested the code. |
| `user_agent` | string(500) | User agent that requested the code. |
| `created_at` / `updated_at` | datetime | Rails timestamps. |

### `discourse_sms_registration_challenges`

One challenge per phone number during local registration. This table exists before an account does,
so it is keyed by phone number rather than by `user_id`.

| Column | Type | Notes |
| --- | --- | --- |
| `id` | integer | Primary key. |
| `phone_number` | string(20) | E.164 number. Unique index; one active registration challenge per number. |
| `sent_at` | datetime | When the code was requested. |
| `expires_at` | datetime | Challenge expiry. Indexed. |
| `attempts` | integer | Failed verification attempts, default `0`. |
| `ip_address` | string(45) | IP address that requested the code. |
| `user_agent` | string(500) | User agent that requested the code. |
| `verified_at` | datetime | When the provider accepted the code. |
| `token_digest` | string(64) | SHA-256 digest of the one-time registration token. Unique index. The raw token is never stored. |
| `token_expires_at` | datetime | Expiry of the registration token. |
| `consumed_at` | datetime | When the token was used to create an account. A consumed token cannot be reused. |
| `created_at` / `updated_at` | datetime | Rails timestamps. |

### `discourse_sms_phone_histories`

Append-only audit history for phone events.

| Column | Type | Notes |
| --- | --- | --- |
| `id` | integer | Primary key. |
| `user_id` | integer | Member ID. Indexed, including a composite `(user_id, created_at)` index. |
| `phone_number` | string(20) | E.164 number for the event. Indexed. |
| `event_type` | string(20) | `bind`, `unbind`, or `verify`. |
| `ip_address` | string(45) | IP address of the request that produced the event. |
| `user_agent` | string(500) | User agent of the request that produced the event. |
| `created_at` / `updated_at` | datetime | Rails timestamps; `created_at` is the event time. |

### How the tables work together

```text
Registration
  registration_challenges
    -> SMS code verified
    -> one-time registration token
    -> account created
         -> phone_bindings   (insert current binding)
         -> phone_histories  (append bind + verify)

Signed-in binding or phone change
  verification_challenges
    -> SMS code verified
    -> phone_bindings   (insert or update current binding)
    -> phone_histories  (append bind / unbind / verify)
```

`phone_bindings` always represents the current state; `phone_histories` records what happened over
time. Challenge rows are temporary process state and are not the source of truth for the binding.

## Phone history

Every important phone-number action is written to `discourse_sms_phone_histories`.

Events are recorded when a phone is first bound, when an old number is replaced, and when an SMS code
is successfully verified (including the current-phone check before a change). Replacing a number
produces `unbind` for the old number and `bind`/`verify` for the new number. A registration that
verified a phone number before signup produces `bind` and `verify` rows once the account is created.
By default bindings, history rows, and challenge records are retained when a user is destroyed or
anonymized. Set `sms_delete_phone_data_on_user_delete` to `true` to delete them together with the
account. Challenge tables still represent temporary process state: verification challenges are
replaced on resend and removed after a successful verification, while registration challenges are
overwritten by a new code request.

History is currently stored for auditing and can be queried from the database or Rails console; it
does not add a member-facing UI.

## Forced phone binding

Set `sms_require_phone_binding` to require a verified phone number before a member can:

- create a topic
- reply to a topic
- send a personal message
- send a chat message (including thread replies and starting a chat thread)

Reading, reading chat, and other account features remain available. Verified members are never
blocked.

Members in `sms_skip_phone_binding_groups` (admins and moderators by default) or listed in
`sms_skip_phone_binding_usernames` are exempt. System accounts, bots, and staged users are always
exempt so automated mail and system messages keep working. Clear the group list if you want to
enforce binding for staff too.

The username list is stored as entries; comma separated values configured by earlier releases are
still accepted.

When an unbound member is affected, a site-wide notice links them to **Preferences → Security** to
bind a phone number. Topic / reply / personal-message endpoints return 403 and the chat message
endpoint returns 403, all with `error_type: "sms_phone_binding_required"` and a displayable reason,
so native clients can open their binding page.

Set `sms_force_phone_binding_redirect` to also redirect unbound members to
`/my/preferences/security` whenever they try to open another page. The redirect uses the same
exemption rules and is skipped on login, signup, account activation, password reset, admin, review,
and wizard pages so the account can still be recovered and the setting can be turned off. The
`/srv/pv` path is also excluded. Enabling the redirect also makes phone binding required; turning it
off restores normal blocking behavior when `sms_require_phone_binding` is still on.

## Webhooks

When a phone binding is verified — on first bind, phone change, re-verification of the same
number, or signup phone verification — the plugin emits the core `user_updated` event. Any
active webhook subscribed to **User updated** (Admin → API → Webhooks) receives it, with the
usual `X-Discourse-Event-Type: user` and `X-Discourse-Event: user_updated` headers. No extra
webhook event type needs to be registered.

The serialized `user` payload gains these fields:

- `sms_phone_masked` — masked phone number, e.g. `+8613******00`; `null` when the member has no
  binding.
- `sms_phone_number` — full E.164 phone number; only present when
  `sms_webhook_include_phone_number` is enabled.
- `sms_phone_verified_at` — verification timestamp; `null` when the member has no binding.
- `sms_phone_source` — only present on the `user_updated` event emitted by this plugin:
  `bind`, `change`, `reverify`, or `registration`.
- `sms_phone_previous_masked` — previous masked phone number; only present for `change`.

Because the fields come from `WebHookUserSerializer`, they also appear on the other user webhook
events (`user_created`, `user_logged_in`, ...) when the member has a binding. Other subscribers
to `user_updated` (for example automation plugins) run for these events as well. The full phone
number is written in plaintext to webhook delivery records, so keep
`sms_webhook_include_phone_number` off unless it is really needed. Verifying the currently bound
number during a phone change does not trigger an event on its own; only the completed binding
does.

## Member experience

- **Preferences → Security** shows whether a phone number is linked. The management section is
  only shown on the member's own preferences page; staff viewing another member's security page do
  not see their own number there.
- The masked number is displayed after verification.
- Administrators can open another member's **Preferences → Security** page and see that member's
  masked bound phone number in a read-only view.
- **Change phone number** starts the same send/verify flow; the old binding stays active until the
  new number is verified. When `sms_allow_phone_change` is off, bound members see a notice instead of
  the change button.
- New-phone forms (signup, bind, and change number) show a required country code selector built from
  `sms_allowed_phone_prefixes`, defaulting to the default country code, followed by the local number.
  Numbers whose prefix is not allowed are rejected with the invalid-phone error. The currently
  bound number can still be verified before a change even if its prefix is no longer allowed.
- When `sms_require_phone_on_signup` is on, the signup form includes a phone verification section.
  The account cannot be created until the phone number is verified; the verified number becomes the
  new account's binding automatically.
- Changing a bound phone number first requires entering the currently bound number; a mismatch is rejected, and a match sends a code to that number. A second code is then sent to the new number. Captcha is used for both sends when `sms_require_captcha` is on.

## Troubleshooting

- **"Captcha is not enabled..."** — install/enable the official `discourse-captcha` plugin, select a
  provider, and save both the site key and secret key.
- **"The SMS provider is not configured"** — fill in both API URLs and verify that the token and
  field names match the provider documentation.
- **The provider rejects every request** — check `sms_auth_header` / `sms_auth_scheme`, and set
  `sms_error_message_json_path` to the path used by the provider's error payload.
- **Every code is reported as invalid** — many providers return HTTP 200 with a JSON flag. Set
  `sms_verify_success_json_path` (for example `success` or `data.valid`) and the expected
  `sms_verify_success_value`.
- **Members cannot request a second code** — check `sms_resend_interval_seconds` and
  `sms_max_sends_per_hour`.
- **Captcha blocks sending** — keep `sms require captcha` enabled in production. It can be disabled
  temporarily for diagnostics, but rate limits remain the only abuse protection in that mode.
- **Members cannot post after enabling enforcement** — add them to `sms skip phone binding groups`
  or `sms skip phone binding usernames`, or make sure they have verified a phone number.
- **Signup says the phone must be verified** — the registration token is missing, expired, already
  used, or was issued for a different number. Verify the phone again and finish signup within
  `sms_registration_token_ttl_minutes`.
- **A native client gets `BAD CSRF` or `sms.app_registration_disabled`** — native clients must use
  `/sms/app/registration/send_code` and `/sms/app/registration/verify_code`, and the forum must enable
  `sms_require_phone_on_app_signup` (independent of the web signup switch). The web
  `/sms/registration/*` endpoints still require a CSRF token.
- **"Too many requests. Please wait..." while requesting an email code** — Discourse core limits
  email login codes to 6 per IP and 3 per email per hour. This is not a plugin limit. Wait for the
  window to pass, use another email address, or clear the `*login-code*` rate-limit keys in Redis in
  a development environment.
- **An unbound member is redirected in a loop** — check that `/my/preferences/security` opens and the
  phone form is visible; the redirect stops as soon as `sms_phone_binding_required` becomes false.
- **Administrators are redirected away from the admin panel** — admin, review, and wizard routes are
  skipped, but the setting itself can also be disabled from **Admin → Settings → Plugins**.

## Security notes

- The external API token is a Discourse secret setting and is never sent to the browser.
- The send request includes the member ID and email; configure blank field names if the provider must not receive them. Registration sends omit both because no account exists yet.
- Verification codes are never stored in the database. Debug codes for configured debug targets are
  kept in Redis with a TTL and are removed after successful verification.
- Registration tokens are stored only as SHA-256 digests, expire after `sms_registration_token_ttl_minutes`, and are consumed when the account is created.
- Registration and phone-change code sending never reveal whether a phone is already bound. Binding checks run only after the SMS code has been successfully verified, which prevents phone-number enumeration.
- A phone number can belong to only one account (database unique indexes).
- Only one active challenge exists per account; a new send replaces the previous challenge.
- Challenges expire and are limited by `sms_max_verification_attempts`.
- Rate limits apply per account, per phone number, and as a resend cooldown.
- Phone bindings, history, and challenge records are retained by default when a user is destroyed or anonymized; enable `sms_delete_phone_data_on_user_delete` to remove them.
- IP addresses and user agents are stored on bindings, history events, and challenges for audit and abuse investigation. They follow the same retention setting as bindings and history.
- When `sms_require_captcha` is on, the send endpoint refuses to run unless captcha is enabled and configured.
- When `sms_require_phone_binding` is on, unbound non-exempt accounts cannot create topics, replies, personal messages, or chat messages.
- When `sms_require_phone_on_signup` is on, `UsersController#create` and the email-code signup path in `SessionController#verify_login_code` reject requests without a valid one-time registration token. The token is bound to the verified phone number, expires, and is single-use.
- The `/sms/app/registration/*` endpoints skip CSRF because native clients have no browser session; they still require Captcha (when `sms_require_captcha` is on), IP/phone rate limits, and a one-time registration token. Do not use them from a browser as a CSRF bypass.
- When `sms_force_phone_binding_redirect` is on, unbound non-exempt members are kept on **Preferences → Security**; login, signup, activation, password reset, admin, review, and wizard routes remain reachable.
- Replacing a bound phone number requires entering and verifying the old number first; a mismatch is rejected. The authorization is session-scoped and expires.
- When `sms_allow_phone_change` is off, bound members cannot start or complete a phone change, including challenges issued before the setting was disabled.
- Administrators can only see a masked phone number; the admin-only status endpoint never returns the full number.

## Development

```sh
# Ruby specs (from a Discourse checkout with this plugin under plugins/)
LOAD_PLUGINS=1 bin/rspec plugins/discourse-sms/spec

# Ruby lint
bundle exec rubocop plugins/discourse-sms

# JS / CSS lint
cd plugins/discourse-sms
pnpm install
pnpm lint
```

The plugin has no runtime gem dependencies beyond Discourse itself.

## License

[Apache License 2.0](LICENSE)

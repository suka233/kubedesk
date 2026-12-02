# Admin console

A single-page web app for managing a server: devices, groups, users, address books,
policies, sessions, the audit log, webhooks, agent tokens and server settings.
Built with Vite, React, TanStack Router and TanStack Query; styled with Tailwind CSS.

## Run it

```sh
pnpm install
pnpm --filter @kubedesk/web-admin dev
```

Open <http://127.0.0.1:5173/admin/>. Requests to `/api` and `/.well-known` are
proxied to `VITE_API_TARGET` (default `http://127.0.0.1:8080`).
Run `tools/dev-server.sh` from the repository root to build and host the console
with a temporary local server and a generated administrator password.

For a development-only mock, run `VITE_API_MOCK=1 pnpm --filter @kubedesk/web-admin dev`.
Sign in with the demo account shown on the mock sign-in page.

Mock helpers (query flags on any URL):

- `?mock=signed-in` starts already signed in as the first seeded admin.
- `?mock=needs-admin` simulates a server that has no users yet.
- `?mock=qr` simulates a visit from outside the allowed networks: the sign-in page shows only a
  QR code, and the mock sign-in page has a button that plays the phone approving it.
- `?mock=scan-signed-in` starts inside a session that came from a scan; add `&ttl=<seconds>` to
  shorten it and watch the end-of-session warning and the return to the code.
- `?mock=captcha` starts after three failed sign-ins: the next attempt has to answer an image.
- `?mock=locked` starts inside a cooldown (`&wait=<seconds>`, default 45).
- `?mock=signed-in-plain` starts signed in as an administrator without two-step verification, which
  shows the reminder at the top of every page.

## Signing in

The sign-in page first asks the server which way this network allows
(`GET /api/v1/auth/admin-login-mode`).

- `password`: username and password, then a verification code when the account has one.
- `qr`: only a QR code. The page asks for a code (`POST /api/v1/auth/qr/start?admin=true`), draws
  its `qr_payload`, and polls `GET /api/v1/auth/qr/{id}` every two seconds with the
  `X-QR-Poll-Token` header until a phone signed in to an administrator account approves it. A code
  that expires, is declined or has been collected is replaced by a new one.

A session from a scan has an access token and no refresh token, and ends at the `expires_at` the
server returns. The console shows the time left, warns two minutes before the end, and then
returns to the sign-in page. A 404 from a management call is checked against the server: if the
session is no longer accepted, it ends the same way. A stored password session met on a network
that requires scanning is dropped when the page loads.

The code is drawn with [`uqr`](https://github.com/unjs/uqr) (MIT, no dependencies).

## Sign-in protections

The server counts failed password attempts and answers with codes the sign-in page acts on.

- `403 captcha_required`: the page fetches `GET /api/v1/auth/captcha`, shows the picture beside an
  answer box and sends `captcha_id` and `captcha_answer` with the next attempt. Selecting the
  picture or "Try another" fetches a new one. An image is good for one try, so the page replaces it
  after every attempt that used it, and clears the answer. With two-step verification the code
  step brings a new image of its own, and six digits alone no longer send the code.
- `429 login_locked`: `error.retry_after` (or the `Retry-After` header) says how many seconds
  passwords are not looked at. The page counts down, keeps the button off, and opens again at the
  end. The image on screen is kept: a wait does not use it up.
- An unknown account and a wrong password read the same ("Incorrect username or password").

The shared API client does not carry these fields, so `src/app/access-api.ts` supplies the sign-in
call, the image, the sign-in log and the release of a cooldown (the same way `qr-api.ts` covers
sign-in by scan).

## Sign-in log

`/login-logs` lists every attempt (`GET /api/v1/login-logs`): when, account as typed, address,
client, method, result and reason. Filter by result, account, address and day; the filters live in
the address bar. The server pages with cursors, so the page has Previous and Next. "Export CSV"
downloads exactly what the filters match (`GET /api/v1/login-logs/export`). The server starts the
file with a byte order mark so spreadsheet apps read it as UTF-8; the page hands the file over as it
comes and adds nothing (the preview server's export starts with one too).

"Release cooldown" (`POST /api/v1/auth/login/unlock`) clears one account or one address, from the
toolbar or from a cooldown row. The server only allows this from an allowed management network; a
session that came from a scan gets a 404, which the dialog explains.

## Account security

`/security` turns on two-step verification for the signed-in administrator: scan the code (or type
the key), then prove it works with one code (`POST /auth/totp/setup`, `POST /auth/totp/enable`).
An administrator without it sees a reminder at the top of every page: a phone can only approve
admin sign-ins from outside the network once two-step verification is on.

## Build and test

```sh
pnpm --filter @kubedesk/web-admin build   # type-checks, then writes dist/ (base path /admin/)
pnpm --filter @kubedesk/web-admin test    # component tests (Vitest + Testing Library + MSW)
```

The production bundle contains no mock code. Serve `dist/` under `/admin/` and answer
unknown paths below it with `index.html` so deep links work.

## Layout

- `src/config.ts` — brand name and other product constants.
- `src/app/` — API client wiring, auth, theme, routes.
- `src/i18n/` — message dictionaries (`en`, `zh`) and formatting helpers.
- `src/ui/` — small shared components (buttons, forms, dialogs, tables, toasts).
- `src/pages/` — one file per screen.
- `src/mocks/` — development and test API mock; never imported by production code.

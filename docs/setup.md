# First run and connected accounts

A fresh installation has no connected accounts. The owner can skip any account, including all of them, and add it later in **Accounts & automation**. Sign-in verifies credentials and discovers destinations. Only **Start Bok** activates the selected services and grants. Viewing setup, importing the server module and editing onboarding settings never start a watcher.

## Deployment

Use one API process per private `PARALLAX_HOME`. Pending verification challenges live in that process. Restarting the API cancels unfinished sign-ins. Serve only over the authenticated private connection.

- Install the user units `parallax-source@.service` and `parallax-attention.service`. Leave instances disabled on a new installation. The service account needs its own systemd user bus and the same private storage environment in all units.
- Set `PARALLAX_MANAGE_WATCHERS=1` for the private API service. Without it the API refuses service operations.
- Set `PARALLAX_OUTLOOK_CLIENT_ID` to a Microsoft public client registration supporting personal accounts and delegated IMAP device authorization. Bok requests IMAP and offline access.
- Telegram uses the installation's application registration in owner-only `telegram.json` with `api_id` and `api_hash`. The app asks for these during sign-in if absent.
- Keep all credentials, sessions, private environment settings and data out of source control. Setup writes `setup.json`, provider JSON and verified SQLite sessions with owner-only permissions. Setup responses never include app passwords, Telegram API credentials, Microsoft access or refresh tokens, or iCloud resource URLs. Verification codes and QR images are transient and sensitive.

## Setup API

All routes require the owner bearer token and return the same full snapshot as `GET /v1/setup`. Send JSON objects on POST and PUT. Validation and conflicts return a short `detail` string. Asynchronous sign-in failures appear in the affected connection's `detail`. Poll while a connection is `connecting` or `link`. A connection can also be `idle`, waiting for a Telegram `code` or `password`, `connected` or in `error`.

- `PUT /v1/setup` changes individual settings. Set `chat_model`, `mail_model` and `messaging_model` to `codex` or `studio`. Defaults are Codex for chat and mail, Studio for WhatsApp and Telegram. The classifier comparison switches are `mail_shadow` (off) and `messaging_shadow` (on). Full server access starts off for both `chat_full` and `background_full`. Set `timezone` to an IANA zone.
- `history` controls historical learning with `all` (default), `365`, `90` or `none`. `background` independently enables processing of new activity. It starts off. After activation source watchers sync regardless of either setting. The attention worker runs for historical learning with connected accounts or for enabled background processing.
- `POST /v1/setup/{provider}/connect` begins one sign-in per provider. For `icloud` and `gmail`, provide `address` and an app-specific `password`. Use the primary iCloud Mail address. For `outlook` provide `address` and complete the Microsoft verification using the displayed `code` and `link`. All three verify IMAP by listing folders and selecting the inbox read-only.
- For `whatsapp`, provide an international `phone` for a Linked Devices pairing code, or an empty object to receive a base64 PNG `qr` for another device. History arriving during pairing is buffered privately until activation, then imported without triggering live jobs.
- For `telegram`, provide an international `phone` and registration values if `telegram_registered` is false. Use `POST /v1/setup/telegram/confirm` with `code`, then `password` only when requested by two-step verification.
- `PUT /v1/setup/{provider}` changes mail settings. Assign distinct `roles` for `sent`, `drafts`, `archive` and `trash` from the returned `folders`. Verify any missing choices before activation. Set `aliases`, a shared `signature` and exact `unsubscribe_hosts` for signed one-click requests. The mailbox grant `allow_changes` starts off. There is no sending grant.
- The iCloud connection returns writable `calendars` and `addressbooks` as names and opaque IDs. Use `PUT /v1/setup` to assign `calendar`, an optional distinct `assistant_calendar`, and `addressbook` by ID. Send null to clear a choice. `auto_calendar` grants event changes, `auto_external` also allows existing bookings, and `auto_contacts` includes new contacts, corrections and photos. Changing your primary destination clears the corresponding grant unless you explicitly set it again.
- `POST /v1/setup/finish` activates setup and returns `complete`. It refuses unfinished sign-in attempts and incomplete mail roles. Check `worker_error` and connection `detail` for service and sync errors. A connected session alone does not establish that synchronization succeeded.
- `DELETE /v1/setup/{provider}` cancels sign-in or stops that provider and removes its credentials, linked session and synced record cache. Drafts, saved items, memory, history and the Telegram application registration remain. Provider originals are untouched. Revoke access separately with the provider. To reconnect, disconnect and sign in again. New connections made after activation start their watchers once configured.

## Messaging history and files

Telegram reads the selected range across available conversations. It records progress per completed conversation to avoid repeating an entire import on reconnect. A changed range starts a new scan. The Telegram sync status is `Loading history` until the scan finishes, then `Receiving` for a watcher or `History imported` for a one-time sync. WhatsApp supplies the history its linked-device protocol delivers. Choosing a wider range later cannot recover messages WhatsApp no longer offers. Narrowing the range changes new imports and learning without deleting earlier records.

Both watchers keep the speaker and quoted text when supplied, including the owner's replies. They skip view-once and expiring messages and avoid sending read receipts. Historical attachments carry metadata only. Live photos and documents with known size up to 50 MiB can be opened from `meta.media.path` in the private workspace. A failed download leaves the message and an availability status. WhatsApp event invitations and live calendar files also contribute their details to message text.

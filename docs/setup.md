# Account setup

All connections are optional. Use **Accounts & automation** on the phone.
Initial sign-in verifies access. **Start Bok** activates configured services and grants.
Check sync separately. Watchers can run even with learning and background actions off.

## Before connecting

- Install the [user services](deploy.md#linux-user-services) and set `PARALLAX_MANAGE_WATCHERS=1`
  for the API. Leave source and attention units disabled on a fresh installation.
- Outlook needs `PARALLAX_OUTLOOK_CLIENT_ID` for a public client with delegated IMAP and offline access.
- Telegram needs `api_id` and `api_hash` in owner-only `telegram.json` or during sign-in.
- Use one API process. A restart cancels unfinished challenges. Treat QR images, codes,
  registration details and sessions as secrets. Review the unofficial WhatsApp client risk before pairing.

## Setup API

Send authenticated JSON under `/v1/setup`. GET returns the current snapshot.
Poll during `connecting` or `link`. Check each account's `detail` and the top-level `worker_error`.

| Request | Effect |
| --- | --- |
| POST `/{provider}/connect` | Start one provider sign-in using the fields below |
| POST `/telegram/confirm` | Submit `code`, then `password` only if requested |
| PUT `/{provider}` | Assign distinct mail `roles` for sent, drafts, archive and trash. Set aliases, signature, exact unsubscribe hosts and `allow_changes` |
| PUT `/v1/setup` | Change the owner settings below |
| POST `/finish` | Reject pending sign-ins or incomplete mail roles. Activate and return `complete` |
| DELETE `/{provider}` | Cancel or disconnect. Remove local session, credentials and sync cache. Retain drafts, saves, notebook, history and Telegram registration. Revoke provider access separately |

iCloud and Gmail take `address` and an app-specific `password`. Use the primary iCloud address.
Outlook takes `address` and returns a Microsoft verification link and code.
Telegram takes an international `phone` and registration if needed. For WhatsApp use
`phone` for a Linked Devices code or `{}` for a QR image.
Accounts added after activation start syncing once configured.

## Owner settings

- Set `timezone` to an IANA name. Optional `preferred_name` and `assistant_name` take
  up to 80 characters each. Leave them blank to keep Bok's usual wording.
- [Model settings](contract.md) are independent per task. Mail review uses Codex and
  message review uses Studio by default. Shell access for a task also requires the
  matching owner permission.
- `history` defaults to `all`. Other values are `365`, `90` and `none`. Narrowing it keeps
  existing records and learned pages. `background`, `chat_full` and `background_full` default off.
  See [access and background work](tools.md) before enabling.
- Select `calendar`, a distinct optional `assistant_calendar` and `addressbook` by returned iCloud ID.
  Set null to clear. Changing the primary destination clears its grant unless explicitly renewed.
  `auto_calendar`, `auto_external`, `auto_contacts` and account-level `allow_changes` default off.

# #1657 - Calendar feed security and reliability: reconnaissance and plan (FOR REVIEW, NOT IMPLEMENTED)

2026-12-16. Nothing in this plan has been coded, deployed, disabled or invalidated. Probes were HEAD
requests only. The single real file probed belongs to Kevin's own accounts. No calendar content was downloaded.

## 1. Reconnaissance evidence

**How the feed works today**
- `services/IcsService.cfc` (TAO-CAL-01, 2026-04-18) writes one static file per user:
  `C:\home\theactorsoffice.com\media-abo\calendar\{recordname without spaces and hyphens}.ics`
  (`getCalendarDir` :41-50, write :190-198).
- IIS serves it as a static file at `https://app.theactorsoffice.com/media-abo/calendar/{Name}.ics`
  (`ajax/calendar-subscription-url.cfm:33-36`, `app/Application.cfc:388,485`). There is no ColdFusion in the path,
  so there is no authentication.

**Live probes (2026-12-16, HEAD only)**

| Request | Result |
|---|---|
| `/media-abo/calendar/` (directory) | 403 (no listing) |
| `/media-abo/calendar/ZzqNoSuchProbe0000.ics` | 404 |
| `/media-abo/calendar/KevinKing.ics` | **200 `text/calendar`**, no authentication, 149 bytes, Last-Modified 2026-06-23 |
| `/media-abo/calendar/kevinking.ics` | **200** (case-insensitive filesystem) |
| `https://dev.theactorsoffice.com/media-abo/calendar/KevinKing.ics` | **200**: production calendars are also served through the dev host |

What the probes show:
- Anyone who can guess a first and last name gets that user's feed.
- The 200 versus 404 difference reveals which names are TAO users (enumeration).

**What a feed exposes**
- Fields come from `IcsService.cfc:93-113`. There is no date cutoff, so a feed holds the user's entire history:
  - event title
  - description (free text: casting, notes)
  - location (addresses)
  - start and end times
  - the user's timezone, in `X-WR-TIMEZONE`
- Prod scale (aggregates only):
  - 228 users have events.
  - 6,170 events in total.
  - 3,702 events have a description.
  - 1,359 events have a location.

**Name collisions (case-insensitive, matching NTFS)**
- 49 users map to 20 shared file names.
- 17 of those users have events.
- Whichever account regenerates last overwrites the file. Subscribers can see another person's calendar, or lose their own.
- Kevin's own accounts 2, 30 and 44 all map to `KevinKing.ics`.

**Other writers of the same folder**
- `include/icsmaker.cfm:262` and `sched/icsmaker.cfm:256` write the same folder with random `CreateUUID()` UIDs.
- `sched/icsmaker.cfm` also has unparameterized SQL (:34, :66), and `sched/Application.cfc:19-24` requires only a session.
- No code includes either file. They run only by URL or by a CF scheduled task.
- `KevinKing.ics` unchanged since 2026-06-23 suggests the all-user legacy task is not running, or is aborting early.
  Only CF Administrator can confirm.

**Reliability defects (`IcsService.cfc`)**
- Times use a fixed hour offset from `timezones.utchouroffset` (:80-89, :146-178). The sign was verified correct, but
  daylight saving is ignored, so times are 1 hour off for about 8 months of the year.
- 40 users have a NULL, empty or '0' tzid. Their offset silently falls back to 0 (UTC).
- The rollover test `LTE 0` moves 00:00 UTC events back a day.
- Defaults disagree: rollover hours 09:00/17:00, but emitted times 12:00/13:00.
- All-day events are not written as `VALUE=DATE`.
- SUMMARY is not escaped. `icsEscape` misses `;` and `\`. There is no 75-octet folding, `trim()` drops the final CRLF,
  and DTSTAMP is server local time marked `Z`.
- UIDs are stable (`tao-event-{eventID}@theactorsoffice.com`, :168), which is correct. Keep them.
- The nightly reconcile (`sched/ics-reconcile-nightly.cfm:59`) only creates missing files and never refreshes existing ones.

## 2. Design

**Dynamic, token-addressed feed**
- No calendar file is stored on disk any more.
- URL: `https://app.theactorsoffice.com/feed/cal/{token}.ics`. An IIS rewrite maps it to `/feed/calendar.cfm?t={token}`.
  The `.ics` suffix and https are what Google "From URL", Apple (`webcal://`) and Outlook "Subscribe from web" expect.
- `/feed/` gets its own minimal `Application.cfc`:
  - no session management
  - `searchImplicitScopes=false`
  - datasource chosen by hostname, as elsewhere
  - nothing else is reachable from that folder
- Each request builds the calendar from the DB. Polling load is small: at most a few hundred users, polled every few hours.

**Tokens**
- 32 bytes from `java.security.SecureRandom`, base64url, so 43 characters and 256 bits.
- The URL carries no userid and no name.
- The DB stores `token_hash = SHA-256(token)` for lookup. Lookup is by indexed hash equality, so there is no string comparison timing leak.
- To show the URL again in the Subscribe modal, the token is also stored encrypted:
  - `token_enc = AES-GCM(token)`, keyed by a new server environment variable `TAO_CALFEED_KEY`.
  - It is read through `application.secrets`, like the Google keys.
  - **If the key is missing, the feed fails closed**: no URL is shown and feeds return 404.
- Any invalid, revoked or unknown token gets 404, the same as a missing file. Responses do not distinguish them.
- Headers:
  - `Content-Type: text/calendar; charset=utf-8`
  - `Cache-Control: private, max-age=900`
  - `X-Robots-Tag: noindex`
  - `ETag` / `Last-Modified` for conditional GETs
- Per-token and per-IP request ceilings, logged to `calendar_feed` (CF log).

**Schema (dev first; full DDL and rollback written at implementation)**
- New InnoDB table `calendar_feed_tokens`:
  - `id`
  - `userid` (indexed)
  - `token_hash CHAR(64) UNIQUE`
  - `token_enc VARBINARY(256)`
  - `created_at`, `revoked_at NULL`, `revoked_reason`
  - `last_access_at`, `access_count`
- At most one active token per user, enforced in the service. A UNIQUE key on (userid, active) is not portable in MySQL,
  so the service revokes the old token and inserts the new one in a single transaction.
- Rollback: `DROP TABLE calendar_feed_tokens`. Nothing else changes, because `taousers` is not altered.

**Revocation and regeneration**
- A "Reset calendar link" button in the Subscribe modal revokes the current token and issues a new one. The old URL returns 404 immediately.
- Tokens are revoked automatically on account cancellation or deactivation, and on admin "revoke" (admin user page).
- The modal shows "last fetched by a calendar app: {last_access_at}" so users can tell whether a link is in use.

**Generator rewrite (inside the new `CalendarFeedService`, which replaces the file writer in `IcsService`)**
- Times are converted with `java.time`:
  `ZonedDateTime.of(localDateTime, ZoneId.of(tzid)).withZoneSameInstant(UTC)`, emitted as UTC `...Z`.
  This is DST-correct, needs no VTIMEZONE, and is accepted by Google, Apple and Outlook.
- Users with an invalid or missing tzid fall back to one documented default (`America/Los_Angeles`, to be confirmed). That is logged once per user.
- Events with no start time become all-day events: `DTSTART;VALUE=DATE` / `DTEND;VALUE=DATE`, with DTEND exclusive.
- RFC 5545 rules:
  - TEXT escaping of `\ ; , newline`
  - 75-octet UTF-8-safe folding
  - CRLF on every line, including the last
  - `DTSTAMP` in true UTC
  - `LAST-MODIFIED` and `SEQUENCE` from the event's update timestamp, if the column exists
- `UID` stays `tao-event-{eventID}@theactorsoffice.com`, so subscribers update in place.
- Add `REFRESH-INTERVAL;VALUE=DURATION:PT1H` and `X-PUBLISHED-TTL:PT1H`. Apple and Outlook honour them; Google ignores them.
- `X-WR-CALNAME` becomes "The Actor's Office". Remove `X-WR-TIMEZONE`, because times are UTC.
- Event window: unchanged (full history) unless you decide on a cutoff. A cutoff would remove old events from subscribers.

**Legacy retirement**
- Delete `include/icsmaker.cfm` and `sched/icsmaker.cfm`.
- Delete `sched/ics-reconcile-nightly.cfm`; a dynamic feed has nothing to reconcile.
- `EventService.fireIcsRegen` becomes a no-op in this release (7 call sites, so no wide edit) and is removed in the next.
- Remove the `userCalendarPath`/`userCalendarUrl` session plumbing (`app/Application.cfc:387-388,484-485`,
  `include/pgload_setup.cfm:28-37`). The modal asks the service for the URL instead.

## 3. Migration (each phase needs your approval)

**Phase A - build and prove on dev (no production impact)**
- Table, service, `/feed/`, rewrite rule, new Subscribe modal (copy URL, `webcal://` link, Google "add by URL" link, Reset).
- Tests:
  - static regression
  - dev DB fixture tests (token issue, revoke, 404 parity, cross-user isolation, DST spring and fall, all-day, escaping and folding)
  - an RFC 5545 validator run on generated feeds
  - real subscriptions from Google Calendar, Apple Calendar (macOS and iOS) and Outlook.com / Outlook desktop to a dev account

**Phase B - production cut-over, one deploy (needs "calendar cut-over approved")**
1. Deploy the table and code. Set `TAO_CALFEED_KEY`.
2. Add one IIS rewrite rule: any `/media-*/calendar/*.ics` serves one static, generic `moved.ics`.
   That file is a single all-day event dated the cut-over day: "Your TAO calendar link has changed - open TAO > Calendar > Subscribe".
   It contains no user data and has the same bytes for every name, so **exposure and enumeration stop instantly**.
   Old subscribers see the notice in their calendar app.
3. Delete every `*.ics` in `C:\home\theactorsoffice.com\media-abo\calendar\` (and `media-abod`). Back up the folder
   first to an offline location outside the web root, then remove the backup after phase C.
4. Pause the legacy CF scheduled tasks (`sched/icsmaker.cfm`; and the nightly reconcile, which is obsolete). Remove the legacy files.
5. Show an in-app banner to users who have events: "Re-subscribe to your calendar". Email is not reliable while the prod
   mail outage (2026-08-17) is open.

**Phase C - end of grace (30 days after B; needs your OK)**
- Change the rewrite from `moved.ics` to **410 Gone** for `/media-*/calendar/*`. The legacy URL space is then closed permanently.
- Also block `/media-abo/` on the dev host. Dev should never serve production media.

**Rollback**
- Phase B rollback = remove the rewrite rule, restore the folder backup and re-enable the old modal.
- That would re-expose the data, so use it only for a functional emergency.

## 4. Decisions needed from you

1. **Containment timing.** Recommended: run Phase B as a standalone emergency step (rewrite rule plus folder deletion), even
   before the new feed is ready. That stops the exposure today, but subscriptions show only the notice until users can
   re-subscribe. Alternatively, wait for Phase A to finish.
2. The fallback timezone for 40 users with no tzid.
3. Event window: full history (today's behavior) or, for example, the last 12 months plus the future.
4. The grace period length (30 days proposed).
5. In CF Administrator, which tasks point at `sched/icsmaker.cfm` and `sched/ics-reconcile-nightly.cfm`, and are they active?

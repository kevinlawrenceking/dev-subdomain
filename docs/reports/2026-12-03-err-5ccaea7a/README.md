# ERR-5CCAEA7A - production rollout prep (HOLD: not approved, not deployed)

Dev commits: `b20b8b6e` (ErrorService root-cause capture), `a0f00d8e` (explicit datasource on three queries). Pushed to origin/dev 2026-12-03.

## Step 0 - confirm what production actually runs

The patches below are built against INFERRED production revisions. The inference comes from line numbers in
production stack traces and from the 2026-10-17 identity-hash table; no production file was read.
Before applying anything, hash the four files on the server and compare with the `assumed prod SHA-256` column:

```
cd C:\home	heactorsoffice.com\wwwrootpp-subdomain_1.5\services
certutil -hashfile ErrorService.cfc SHA256
certutil -hashfile AuditionRoleTypeService.cfc SHA256
certutil -hashfile ContactService.cfc SHA256
certutil -hashfile TicketService.cfc SHA256
```

A mismatch means that patch must be rebuilt against the real file. Do not force it.

| file | assumed prod revision | assumed prod SHA-256 | SHA-256 after patch | lines | patch | basis |
|---|---|---|---|---|---|---|
| services/AuditionRoleTypeService.cfc | acc48360 | d648b0ce2ca14acdd67e0b8e1dd44e24e46fb6b9f180fa20cc2f9de3fd1cc272 | 3bf7676b121bce8c0af5d05913094cc679110b7f088c3ad27e871b68667ee082 | +1/-1 | 01-AuditionRoleTypeService.patch | prod assumed identical to acc48360 (file unchanged since 2026-01) |
| services/TicketService.cfc | acc48360 | 94ad91af5280c0f5fdbee98d990994f58a778ad6b3187db0d7708d387cab3e7c | 66914a1bb88e7220608394024ddfae50e7fc2cbf03054542d29352fb23b8bb43 | +1/-1 | 02-TicketService.patch | prod assumed identical to acc48360 (file unchanged since 2026-01) |
| services/ContactService.cfc | 6d738377 | a35982527e1c379b375afab0f6a81bb749fd4cd38dfc2fc15079b8fddd391af2 | 8b8491e1aaa1c02414669c04655c5dfe2dee585fb4ca55774eeb2f7af7cd28f4 | +1/-1 | 03-ContactService.patch | prod assumed = 6d738377 (2026-07-09): only revision whose query sits at the prod-reported line 1485 |
| services/ErrorService.cfc | a99cd5cd | 9dd79fdc648185a6cae72f975ad62804731319a6519a16d737ed882d974f3086 | 035fba588c606bc9abf8924c4bf6a8f8aa9d434fd7088ebab638fe1a2a46e75f | +150/-8 | 04-ErrorService.patch | prod assumed = a99cd5cd (2026-06-22); patch = d35d1562 prerequisite + b20b8b6e |

Hashes are of the git blob bytes (CRLF preserved as committed).

## Patch notes

- 01, 02, 03 change one `<cfquery>` opening tag each. SQL, parameters and result names are untouched.
- 03 deliberately does NOT promote dev's ContactService.cfc (about 260 lines ahead of production).
- 04 carries the prerequisite ErrorService changes from `d35d1562` (captureHandled, column clamps, no-chain
  fallback) plus `b20b8b6e`. captureHandled is additive; nothing in production calls it unless those ajax
  handlers are also deployed.

## Reinitialization

`application.services.errorService` is a singleton built in the Application.cfc pseudo-constructor only when
`application.services` is missing, and in onApplicationStart. A new ErrorService.cfc on disk is therefore NOT
used until the TAO_PROD application restarts (applicationTimeout is 11 days). There is no reinit URL in the code.
The three datasource patches need no restart (services are created per request).

A restart of TAO_PROD (shared by app/, ajax/, include/, setup/, database/, oauth/, sched/) rebuilds:
- `application.services` (errorService, auditionSubmitSiteUserService)
- `application.secrets` (re-read from server environment variables: Google OAuth, PayKickstart, icon.horse)
- `application.features` (feature flags reloaded from the `feature_flags` table) and `application.perfLogging`
- `application.rev`, dsn and media path values (already rewritten on every request)

Not verified here: whether the chosen restart method keeps user sessions. A CF service restart drops them;
an application-only stop normally does not. Requests in flight during the restart can fail once.

## Rollback

Restore the four backed-up files, restart the application again for ErrorService, re-check hashes.
No schema or data change. Git: `git revert a0f00d8e b20b8b6e`.

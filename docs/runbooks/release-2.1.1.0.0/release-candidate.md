# Release 2.1.1.0.0 - release candidate (TAO-REL-001)

Branch `release/2.1.1.0.0`, built 2026-12-23 from `origin/dev` (`7d79f88a`). Local only. Not pushed, not deployed.

## 1. Composition

| Commit | Origin | Content |
|---|---|---|
| `6b8f637a` | cherry-pick -x of `67437e6a` | #2833: explicit datasource on `SELcontactdetails_24683` (`services/ContactService.cfc`), regression test, removes a tracked `.pyc` |
| `ee2c3a79` | cherry-pick -x of `7cfa77ef` | patch 06, README and checklist updates, patch-route test |
| (this commit) | new | this document |

`origin/dev` already carries the remaining release code (`8e435848` accepted on DEV at `7d79f88a`). The release adds nothing else.

The README and checklist refer to the release code as `67437e6a`. That SHA is the pinned code reference and exists in the local repository (`dev`). It is not on this branch. Every deployable file here is byte-identical to `67437e6a`: all 42 paths in `prod-files.txt` were diffed (0 differences). Use `67437e6a` with `identify_prod_revisions.py --release` and `build_contact_info_prod.py --rev`, or substitute this branch's tip; the result is the same.

## 2. Verification (2026-12-23)

- Deployable change versus baseline: `services/ContactService.cfc` only (plus one `.pyc` removal). No security, Google OAuth or calendar file is present. No incident documentation is present.
- Required fixes (13 verid-46 tickets, #2817, #2833) are all in the tree: baseline `7d79f88a` already contains the 13 and #2817, this branch adds #2833.
- 42-file manifest: 42 of 42 identical to `67437e6a`.
- `build_contact_info_prod.py --rev HEAD --check`: OK, SHA-256 `2f421708397059cbf52d23fd693a5428b3ff4053fd830b62335bed2d8895ccb1`, as documented.
- ContactService patch strategy unchanged (README section 2): copy if prod is `5287f3e5` or `a0f00d8e`; patches 05 then 06 if `6d738377` (final hash `cfa146b0f6dedb39feb68647e4827595b00342b9f6c4fc246f66747296af5f48`).
- Regression suite, all of `tests/regression`:
  - Without database credentials: 222 run, 0 failed, 25 skipped.
  - With `TAO_DB_*` set (database-backed tests; PROD access is through a SELECT-only cursor, test writes go to the dev schema only): 222 run, 0 failed, 2 skipped (node and jsdom absent).
  - Reproduce: `python -I -m unittest discover -s tests/regression -p "test_*.py" -t tests/regression`.

## 3. #2833 DEV retest (after the push and a Hostek DEV git pull)

1. Fingerprint `services\ContactService.cfc` on the DEV root. Expect SHA-256 (CR removed) `578ff95b27f54c3d...` (first 16 hex, copy route).
2. Log in on `dev.theactorsoffice.com` as a user with team members. Open the dashboard. The My Team panel must load.
3. SQL (dev schema, read-only): `SELECT COUNT(*) FROM error_tickets WHERE created_at > NOW() - INTERVAL 15 MINUTE AND script_name LIKE '%myteam%';` Expect 0.
4. Edge cases: a user with no team members (empty panel, no exception); a brand-new user.

## 4. Production fingerprint (Step 0, read-only)

Run README section 3 on the production server, then:

```
python -I scripts/release/identify_prod_revisions.py tao-2.1.1-prod-hashes.txt --release 67437e6a
```

Decide each non-RELEASE row before deploying. ContactService decides copy versus patches 05 + 06.

## 5. Backup, deploy, smoke test, rollback (operator, production)

Backup (before any copy):

```powershell
$root  = "C:\home\theactorsoffice.com\wwwroot\app-subdomain_1.5"
$bk    = "C:\home\theactorsoffice.com\_backup\2.1.1.0.0-" + (Get-Date -Format yyyyMMdd-HHmm)
foreach ($f in (Get-Content "$env:TEMP\prod-files.txt")) {
  $src = Join-Path $root $f
  if (Test-Path $src) {
    $dst = Join-Path $bk $f
    New-Item -ItemType Directory -Force (Split-Path $dst) | Out-Null
    Copy-Item $src $dst
  }
}
"Backup at $bk"
```

Deploy order, smoke test and rollback are in README sections 5 and 6 and are unchanged. Summary of the order: new files, then services, then pages, with `include\contact_info.cfm` taken from the generated variant; restart TAO_PROD for ErrorService; re-fingerprint.

Rollback: copy `$bk` back over `$root` keeping relative paths, delete the five new files, restart TAO_PROD, re-fingerprint against the Step 0 hashes.

## 6. Authorization status

No push, deployment, database write or ticket status change has been made or is authorized by this document. A push needs a standalone SR-1 "PUSH GO" naming `origin/dev..release/2.1.1.0.0`. Hostek DEV deploys by panel git pull.

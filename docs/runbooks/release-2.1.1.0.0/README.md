# Release 2.1.1.0.0 - production deployment package (PREPARED, NOT EXECUTED)

Prepared 2026-12-16 by Claude Code for Kevin King. Nothing here has run on production. Every
production step is operator-executed, after DEV acceptance and an explicit deploy decision.

- Release code revision: `dev` @ `67437e6a` (2026-12-17: the #2833 datasource line on top of `8e435848`, the code
  Kevin accepted on DEV at `7d79f88a`). `8e435848..67437e6a` changes one application line
  (`services/ContactService.cfc`, `SELcontactdetails_24683`); everything else in that range is docs and tooling.
  `origin/dev` = `7d79f88a` (verified 2026-12-17). Push still needs a SR-1 instrument.
- Pre-release base: `acc48360` (the parent of the first release commit `b20b8b6e`).
- Scope: 13 verid-46 tickets plus #2817 (accepted on DEV) plus #2833 (added 2026-12-17; needs one targeted DEV
  retest, see the acceptance checklist). #1657 calendar and the Google OAuth work (#2143, #2015) are **not** in this
  release: they ship separately (`docs/reports/2026-12-17-tao-001-002-release-readiness.md`).
- Database: **no schema or data change.** `git diff acc48360 67437e6a -- database/` is empty.
- Production target: `C:\home\theactorsoffice.com\wwwroot\app-subdomain_1.5`. This is a file copy and
  not a git checkout, so every file must be fingerprinted before it is overwritten.

## 1. The gitignored `contact_info_PROD.cfm` issue (resolved)

**Problem.** Production must not show the Master Directory "Book" until the WO-8 promotion. The tracked
`include/contact_info.cfm` gates the Book with a host test (`ListFirst(cgi.server_name, ".") NEQ "app"`).
That test fails open on any production hostname that is not `app.*`. Production therefore runs a variant
with that one assignment hard-set to false. The variant was edited by hand and lived only in the
gitignored `include/contact_info_PROD.cfm`. It was not reproducible, and it could silently miss a later
fix. #2827 is exactly that kind of fix: it adds a security guard to `contact_info.cfm` that the variant must also carry.

**Resolution.** The variant is now built by a version-controlled script from the committed dev file:

```
python -I scripts/release/build_contact_info_prod.py --rev 67437e6a
python -I scripts/release/build_contact_info_prod.py --rev 67437e6a --check   # prints OK + hashes
```

- Output: `include/contact_info_PROD.cfm`. It stays gitignored; the script and the dev file are versioned.
- On production it is deployed **as** `include\contact_info.cfm`.
- The script refuses to build (exit 2) if the dev Book gate has changed, has been duplicated, or a hard
  false is already present. No guessing.
- Proven: for `9ae8eb03` (contact_info.cfm is unchanged in `8e435848`) it reproduces the previous hand-made variant exactly, apart from the banner
  wording. The output keeps the #2827 guard: `getContactOwnerId`, the "Relationship not found" branch and its
  closing `</cfif>`.
- Expected output fingerprint for `67437e6a` (unchanged since `8e435848`; re-verified 2026-12-17): SHA-256 `2f421708397059cbf52d23fd693a5428b3ff4053fd830b62335bed2d8895ccb1`
  (LF file, so raw = CR-stripped; 77,013 bytes).
- Tests:
  - `tests/regression/test_release_prod_variant.py` (5 tests) always runs. It builds from the tracked
    file and fails if the gate changes, the guard is lost, or anything but the gate block differs.
  - `test_book_stabilization.ProdVariant` checks the generated file when it is present.

Permanent alternative (recommended follow-up, needs "commit approved"): change the tracked gate to
an allow-list that fails closed. For example, enable the Book only when `ListFirst(cgi.server_name, ".")`
is `dev` or `uat`. Production could then deploy the tracked file verbatim and the variant could be
retired. Not done here, because it changes code that is already accepted for DEV testing.

## 2. Hidden prerequisites (must be on production or the page breaks)

| Needed by | Prerequisite | Why |
|---|---|---|
| `include/contact_info.cfm` (#2827) | `services/ContactService.cfc` with `getContactOwnerId` | Called on every contact page view; missing function = exception |
| `include/contact_info.cfm` | `include/book_feature.cfm` (added d35d1562, 2026-11-05; not in the 14-ticket commits) | `cfinclude template="book_feature.cfm"`; missing = exception |
| `include/remoteUpdateC*.cfm` (#2825) | `services/ContactItemService.cfc` with `getOwnedItemContactId` | Ownership check before edit/delete |
| 5 audition/appointment forms + wizard (#2832) | new `services/DateValidationService.cfc`, new `include/form_field_error.cfm` | `checkIsoDate`, field error page |
| `include/exportContacts.cfm` (#2828-2831) | new `services/XlsxWriterService.cfc` | Excel writer |
| `include/contacts*.cfm` (#2823) | new `include/contact_namesort.cfm`, new `include/qry/contact_lastname_sort.cfm` | Sort choice + SQL expression |

**ContactService.cfc is the known hazard: production's revision changed recently.** Prod error
line numbers (`error_tickets.tag_context`, read 2026-12-16) date it:

| Prod error date | Function | Prod line | Revisions whose query spans that line |
|---|---|---|---|
| 2026-07-05 | SELcontactdetails_24515 | 1436 | pre-`6d738377` |
| 2026-08-28 to 2026-11-02 (5 errors) | SELcontactdetails_24515 | 1485 | `6d738377` only (query 1473-1489) |
| 2026-10-05 | SELcontactdetails_24683 | 1693 | `6d738377` only (query 1676-1698) |
| **2026-12-11** | SELcontactdetails_24683 | **1952** | **`5287f3e5`, `a0f00d8e` or later** (query 1935-1957) |

So production's ContactService was `6d738377` until at least 2026-11-02 and was **replaced between
2026-11-02 and 2026-12-11** with a WO-8-era copy. That copy already contains the DIR-LNK WO-6/7/8
ContactService code. This package does not change that, but you should know it happened. Step 0 decides which case applies:

- **Prod = `a0f00d8e` or `5287f3e5`.** Copy the release `services/ContactService.cfc`.
  The identify tool will list only release commits between them (`16076d1c`, `8e435848`, `67437e6a`, and `a0f00d8e` for `5287f3e5`).
  No further DIR-LNK code is added, because it is already there.
- **Prod = `6d738377`.** Do NOT copy: a copy would add five unreleased DIR-LNK
  commits. Apply `prod-patches/05-ContactService-a0f00d8e-2827.patch`, then
  `prod-patches/06-ContactService-2833.patch`. 05 adds the a0f00d8e datasource line plus `getContactOwnerId`;
  06 adds the #2833 datasource line (line 1676, `SELcontactdetails_24683`). Both are byte-identical to dev.
  - Pre-image SHA-256 (before 05): `a35982527e1c379b375afab0f6a81bb749fd4cd38dfc2fc15079b8fddd391af2`.
  - After 05: `1339268b4c5fec721378c371a7f317e31d77aa049bb13227bd82673099d4ae6d` (= the pre-image of 06).
  - After 06 (final): `cfa146b0f6dedb39feb68647e4827595b00342b9f6c4fc246f66747296af5f48`.
  - Verified 2026-12-17 with `git apply` of 05 then 06 on the `6d738377` blob. Tests:
    `test_release_prod_variant.ProdContactServicePatch` and `ProdContactServicePatch2833`.
  - It supersedes `docs/reports/2026-12-03-err-5ccaea7a/03-ContactService.patch`.
- **Anything else** (UNKNOWN). Stop and diff the server file.

The DIR-LNK exclusion is also covered on the page side: the generated `contact_info.cfm` hard-disables
the Book, and `include/book_feature.cfm` sets `request.bookFeatureEnabled = false`. No release file calls a
WO-6/7/8 entry point while those flags are false.

## 3. Step 0 on production - fingerprint, then identify (read-only)

On the production server (PowerShell; reads files only):

```powershell
$root = "C:\home\theactorsoffice.com\wwwroot\app-subdomain_1.5"
$files = Get-Content "$env:TEMP\prod-files.txt"   # copy of docs/runbooks/release-2.1.1.0.0/prod-files.txt (42 paths)
$sha = [Security.Cryptography.SHA256]::Create()
$out = foreach ($f in $files) {
  $p = Join-Path $root $f
  if (Test-Path $p) {
    $b = [IO.File]::ReadAllBytes($p) | Where-Object { $_ -ne 13 }
    "{0} {1}" -f $f, (-join ($sha.ComputeHash([byte[]]$b) | ForEach-Object { $_.ToString("x2") }))
  } else { "{0} MISSING" -f $f }
}
$out | Set-Content "$env:TEMP\tao-2.1.1-prod-hashes.txt" -Encoding utf8
```

Bring the output file back to this workstation and run:

```
python -I scripts/release/identify_prod_revisions.py tao-2.1.1-prod-hashes.txt --release 67437e6a
```

Each file gets a verdict:

| Verdict | Meaning | Action |
|---|---|---|
| RELEASE | Production already has the release content | Copy not needed |
| BASE | Production has the pre-release `acc48360` content | A straight copy ships only this release |
| OLDER | Production has an older revision | The tool lists every commit a straight copy would also ship. Ship those only if they are accepted work (for example the Oct 8 security batch d35d1562); otherwise build a minimal patch, as for ContactService |
| UNKNOWN | Production has a hand edit no commit matches | Do not overwrite. Diff the server file first |
| MISSING | File absent on production | Expected for the 5 new files. For anything else it is an undeployed prerequisite |

The tool exits 1 while any file is OLDER or UNKNOWN. Deploy only when every row has a decision.

## 4. Release manifest

Hashes are the first 16 hex characters of SHA-256 with CR removed (the convention of
`docs/runbooks/2026-10-08-prod-file-fingerprints.md`). "Base" is `acc48360`; "Release" is `67437e6a`
(re-computed 2026-12-17; only the ContactService row changed from `8e435848`).

| File | Ticket(s) | Base | Release |
|---|---|---|---|
| `ajax/import-auditions/recompute.cfm` | 2822 | 633441c5c876c11c | 86125d9a4f3b2e22 |
| `ajax/setup-wizard/save-step4.cfm` | 2832 | d5ce7f35707e63b8 | 247a6bf604e4c3ae |
| `app/assets/js/audition-import.js` | 2822 | ad9654a2ac24a021 | 30336b647bb3f35b |
| `app/setup-wizard/steps/step4.cfm` | 2832 | c15b5c5c0420ace1 | f190b7cfc09d0e70 |
| `include/appoint-add.cfm` | 2832 | 9f0fcfb6555bfafc | 498ae4bf228774e2 |
| `include/appoint-add2.cfm` | 2832 | 1a6b756ddc5e8d8e | 1ad662e18567d04c |
| `include/appoint-update.cfm` | 2832 | cb53231689e80141 | 60941be3e4f30e74 |
| `include/appoint-update2.cfm` | 2832 | 50ebd66f60b3ce57 | d52c08e9f1291c11 |
| `include/audition-add.cfm` | 2832 | b61067f3e4dfab44 | 8891fbce438f1330 |
| `include/audition-add2.cfm` | 2832 | 0bb2957b49d3bb17 | 5b7a4fccfa5b63ff |
| `include/contact_info.cfm` = **generated variant** | 2827 | 556e2e9afbfff73f (dev file) | 2f421708397059cb (variant) |
| `include/contact_namesort.cfm` (new) | 2823 | - | 639204d69ad3df01 |
| `include/contact_pane.cfm` | 2825, 2817 | 78e6ccba937b69ba | fd1a90c16ca2bcae |
| `include/contacts.cfm` | 2823 | 104ea93ae01cc639 | 69d8e98bf49b0a74 |
| `include/contacts_ss.cfm` | 2823 | 090d8f99586cdad0 | 5c3122bf823b7bb1 |
| `include/contacts_table.cfm` | 2823 | 89ec7e22e5f65c0d | a20713fe358d97b6 |
| `include/exportContacts.cfm` | 2828-2831 | ee894c1ce16d3f8d | 57cb0a0d4f4f68df |
| `include/form_field_error.cfm` (new) | 2832 | - | 6f6b466d9c86a0c9 |
| `include/import-auditions.cfm` | 2822 | 341c96ae4c355e32 | e2723b0647f944a3 |
| `include/qry/audprojects_ins_401_1.cfm` | 2132 | 9f6803d99f43902a | 1b1eb579e443bec2 |
| `include/qry/contact_lastname_sort.cfm` (new) | 2823 | - | 54243c148bcdc5d3 |
| `include/qry/contacts_gallery.cfm` | 2823 | 76d2b1840f52efa2 | 9fa4d5e2425bfde2 |
| `include/remoteUpdateC.cfm` | 2825, 2817 | a0097eb723ae80a9 | 57ae69ce1dd48c10 |
| `include/remoteUpdateCUpdate.cfm` | 2825, 2817 | ed852184a9f6ee72 | b08ca8290b4ecc1c |
| `include/remote_aud_project_update.cfm` | 2132 | 09fe0fb525e4f11a | 22d0160ba3a252a8 |
| `include/remote_aud_project_update2.cfm` | 2132 | 364ec260cdd89ddf | 7bb892aaeb92b73e |
| `include/remoteaudaddform.cfm` | 2832 | 2c74515d8b6e4c34 | 55c97196cebf8275 |
| `include/remoteaudaddform2.cfm` | 2832 | da08b59c061f5309 | a07ff6741bf2393d |
| `include/remoteaudupdateform.cfm` | 2832 | 040a7ff1b72df884 | c7778cac5ab5c343 |
| `include/remoteaudupdateform2.cfm` | 2832 | a73f4709cbfa3655 | 3978cccffcc5e320 |
| `services/AuditionImportService.cfc` | 2822 | 833f51f5fa04e806 | bbd92c79656b77e1 |
| `services/AuditionProjectService.cfc` | 2132, 2557, 2832 | 47deeeeadb35ced0 | 1e84dd9c6218a15a |
| `services/AuditionRoleTypeService.cfc` | 2821 (a0f00d8e containment) | d648b0ce2ca14acd | 3bf7676b121bce8c |
| `services/ComponentService.cfc` | 2811 | 5a9882491f25798f | 2dfe119886fe013d |
| `services/ContactItemService.cfc` | 2825, 2817 | b6626e42e591d06f | b1d767c6d8f51d77 |
| `services/ContactService.cfc` (copy only if prod is `5287f3e5`/`a0f00d8e`; patches 05 + 06 if `6d738377`) | 2821 (a0f00d8e), 2827, 2833 | f7840993e711f687 | 578ff95b27f54c3d (copy) / cfa146b0f6dedb39 (patches 05 + 06) |
| `services/DateValidationService.cfc` (new) | 2832 | - | fcfe7f38b04fbb84 |
| `services/ErrorService.cfc` | 2821 | fc8c888f5b60cce0 | f5c70b160e4cf2ec |
| `services/PageAppLinks.cfc` | 2811 | 4f469ed680d524ab | 0dd0589bf310903c |
| `services/TicketService.cfc` | 2821 (a0f00d8e containment) | 94ad91af5280c0f5 | 66914a1bb88e7220 |
| `services/XlsxWriterService.cfc` (new) | 2828-2831 | - | dc99f96bedc43798 |
| prerequisite: `include/book_feature.cfm` | (2827 dependency) | (absent at base) | must exist and set `request.bookFeatureEnabled = false` |

For ErrorService, `docs/reports/2026-12-03-err-5ccaea7a/04-ErrorService.patch` already covers the inferred
production revision (a99cd5cd). Use it if Step 0 reports OLDER for that file.

## 5. Deploy order (production, after Step 0 decisions)

1. **Backup.** Copy every file in the manifest that exists on production into
   `C:\home\theactorsoffice.com\_backup\2.1.1.0.0-<yyyymmdd-hhmm>\`, keeping relative paths. Record the
   backup path. The rollback depends on it.
2. **New files first** (nothing references them yet): DateValidationService, XlsxWriterService,
   form_field_error, contact_namesort, qry/contact_lastname_sort. Add book_feature.cfm here if Step 0 says MISSING.
3. **Services**: AuditionRoleTypeService, TicketService, ComponentService, PageAppLinks,
   AuditionProjectService, AuditionImportService, ContactItemService, ContactService (copy, or patch 05 then 06, per Step 0), ErrorService.
4. **Pages and includes**: everything else, with `include\contact_info.cfm` taken from the generated variant.
5. **ErrorService only takes effect after a TAO_PROD application restart** (singleton; see
   `docs/reports/2026-12-03-err-5ccaea7a/README.md`, "Reinitialization"). Plan the restart for low traffic, or
   accept that #2821 capture starts at the next natural restart.
6. Re-run the Step 0 fingerprint. Every file must now report RELEASE, except contact_info.cfm (variant hash) and ContactService
   if patches 05 + 06 were used (final hash `cfa146b0…`).

Production smoke test (5 minutes):
- Open a contact. It renders, and no Book band shows.
- Open `?contactid=` with another user's id. Expect "Relationship not found".
- Export contacts to Excel and open the file.
- Add an audition with a 5-digit year. Expect the field error, not an exception.
- Use the relationship list Sort by Last name.
- Open the dashboard. The My Team panel loads (#2833).
- Edit and delete a branded social link.

Then check `error_tickets` for new rows from the deploy window.

## 6. Rollback

No schema or data change, so rollback is a file restore:

1. Copy the backup folder from step 1 back over `app-subdomain_1.5`, keeping paths.
2. Delete the five new files (and book_feature.cfm only if this deploy added it).
3. If ErrorService was restored and the app was restarted for the deploy, restart TAO_PROD again so the old singleton is rebuilt.
4. Re-fingerprint. Every file must match the backup hashes recorded in Step 0.

Data written while the release was live stays valid under the old code:
- #2557 rows get a project date where they used to get NULL.
- #2822 stores an extra `audcatid` import fact, which old code ignores.
- #2823 stores a session-only sort choice.

## 7. Known risks and corrections

- **Datasource on the new ownership checks: DONE in `8e435848`.** `getContactOwnerId` (#2827) and
  `getOwnedItemContactId` (#2825) now use the a0f00d8e expression. Tests are in `test_dec3_rootcause_dsn.OwnershipChecksExplicitDatasource`.
- **#2833: fixed in `67437e6a` (2026-12-17).** History: ERR-F7EE56EB (prod `error_tickets.id` 626, 2026-12-11) failed in
  `SELcontactdetails_24683`, the dashboard "My Team" query reached through `include/qry/myteam_499_1.cfm:3`.
  It is the same error class as the a0f00d8e containment but a different query: `a0f00d8e` covered
  `SELcontactdetails_24515`, `SELaudroletypes` and `SELtickets_24473`. The earlier mapping of #2833 to a0f00d8e was an inference and is withdrawn.
  - Fix: the same one-line `datasource=` on `SELcontactdetails_24683` (copy route, or patch 06 on the patch route).
  - Production smoke: open the dashboard; the My Team panel loads.
- Shared CF instance: dev and production run each other's files (`project_shared_cf_cross_site_execution`).
  A production verification can be satisfied by dev code. Confirm with fingerprints, not behavior.
- Prod mail outage (Aug 17) is unrelated, and none of the 14 tickets in scope depends on mail.

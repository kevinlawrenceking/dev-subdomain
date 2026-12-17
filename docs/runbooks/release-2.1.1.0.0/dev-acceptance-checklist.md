# Release 2.1.1.0.0 - DEV acceptance checklist (13 release tickets + #2817 + #2833)

Target: `https://dev.theactorsoffice.com`, schema `new_development`, code `dev` @ `8e435848`.

**Status 2026-12-17.** Kevin reported this checklist PASSED on DEV at `7d79f88a` (= `8e435848` code). Do not repeat it.
The only change since then is `67437e6a` (#2833, one datasource line in `services/ContactService.cfc`). It needs only
the targeted retest in the #2833 section below, after `67437e6a` is pushed and pulled on Hostek DEV.

**Pre-check (do first).** Dev and prod share one CF instance, and the dev host has served stale code
before (2026-10-08). Before testing, confirm that the dev web root actually has the release files.
Run the Step 0 fingerprint from `README.md` against the dev root and expect RELEASE on every row
(for `include\contact_info.cfm`, dev runs the tracked file, not the variant). Without this, a pass or
fail proves nothing.

Automated baseline (2026-12-16, `8e435848` plus the release tooling commit): `python -I tests/regression/run_all.py`.
- Without DB credentials: 215 run, 0 fail, 22 skipped.
- With `TAO_DB_*` set: 213 pass, 0 fail, 2 skipped (node + jsdom not installed). See the work-order report for the skip inventory.

Use two test users, **A** and **B**. Each row: steps, expected result, SQL check (dev), edge cases.

## Auditions and projects

**#2132 - pay rate saves without an income type**
1. As A, open an audition > Project details > Update. Enter a pay rate and leave the income type blank. Save.
2. Expected: the modal closes, the page reloads, and the pay rate shows. A rejected save keeps the modal open with your input and a message.
3. SQL: `SELECT r.payrate, r.incometypeid FROM audroles r JOIN audprojects p ON p.audprojectid=r.audprojectid WHERE p.audprojectid=<id>;` The pay rate is set and the income type is unchanged.
4. Edge cases:
   - Income type "Unknown" (0) saves.
   - A project of user B (tamper the id in devtools) is rejected and nothing changes.
   - A double-click Save gives one write.

**#2557 - Direct Booking gets a date**
1. Add Audition > Direct Booking with no appointment date. Save.
2. Expected: the booking appears with today's date and is not missing from date-sorted lists.
3. SQL: `SELECT audprojectdate, projdate FROM audprojects WHERE audprojectid=<new id>;` Both are today, not NULL.
4. Edge case: with an explicit date, that date is kept.

**#2832 - strict yyyy-MM-dd audition and appointment dates**
1. In Add Audition, type year `20266` (Chrome allows 5 digits). Save.
2. Expected: a field message, then "Nothing was saved" with a link back. No exception page.
3. Repeat on:
   - remote add (`remoteaudaddform`)
   - update (`remoteaudupdateform`; blank is now refused with a message)
   - appointment add and update
   - setup wizard step 4 (JSON message; blank = today)
4. SQL: no new `audprojects` or `events` row for the rejected attempts. `SELECT COUNT(*) FROM error_tickets WHERE created_at > NOW() - INTERVAL 1 HOUR;` is unchanged.
5. Edge cases:
   - `2026-02-30` is refused.
   - `1899-12-31` is refused.
   - `2099-12-31` is accepted.
   - Blank on a direct booking is accepted (the #2557 path).

**#2822 - import category and subcategory**
1. Import an auditions file with category text `TV - One Hour`. Also try an en dash, a category only, a subcategory only, and nonsense text.
2. Expected:
   - The review grid shows linked Category and Subcategory selects, preselected.
   - A category on its own selects that category's "Other".
   - Nonsense text is flagged with its own message.
   - Changing the category refreshes the subcategory list.
3. Finalize. Each audition gets the chosen pair.
4. SQL: `SELECT audprojectid, audsubcatid FROM audprojects WHERE userid=<A> ORDER BY audprojectid DESC LIMIT 10;` matches the grid. The audcatid fact is present in the staging facts.
5. Edge cases:
   - A mismatched pair submitted via devtools is rejected at save and at finalize.
   - Refresh Validation keeps a category whose subcategory is pending.

## Relationships

**#2823 - sort by last name**
1. On the Relationships table, choose Sort by: Last name. Then switch to the gallery.
2. Expected: both views sort by surname, and the choice persists across tabs, tags, import links and reload.
   - O'Brien and Smith-Jones are sorted correctly.
   - "(I)" disambiguators are ignored.
   - "Jr" and "III" are ignored.
3. Edge cases:
   - `?namesort=xyz` is ignored.
   - Paging, search and filters still work.
   - The largest list loads in under ~1 s.
   - Known limit: "de la Cruz" sorts under "Cruz".

**#2825 and #2817 - branded social links: edit and delete**
1. On a contact with a Facebook, Instagram or IMDb link, the social section shows a type label with a pencil.
2. Pencil > edit the URL > Save: it persists. Pencil > Delete: the icon and the row disappear.
3. SQL: `SELECT isdeleted FROM contactitems_tbl WHERE itemid=<id>;` gives 1 after delete (soft delete).
4. Edge cases:
   - As B, open `remoteUpdateC` with A's itemid. Expect "This item is no longer available".
   - POST an update with A's itemid as B. Expect a redirect to /app/contacts/ and no write.
   - Unbranded links are unchanged.

**#2827 - contact page contactid guard**
1. Open your own contact: it renders normally.
2. Expected "Relationship not found" inside the normal layout (footer scripts still load) for each of:
   - `/app/contact/?contactid=<B's contact>` as A
   - `?contactid=abc`
   - `?contactid=0`
   - a deleted contact
3. As an Admin role, B's contact renders.
4. Log: `contact_page_guard.log` has one line per refusal.
5. Book stays hidden on dev only if `request.bookFeatureEnabled` is false. It is false, so no Book band anywhere.

**#2828, #2829, #2830, #2831 - contact Excel export**
1. Contacts > Export to Excel, for all contacts and for a selection.
2. Expected: the `.xlsx` opens in Excel and LibreOffice.
   - Sheet "Contacts Export", bold header, same column order as before.
   - Dates are real dates.
   - Phone numbers keep leading zeros.
   - Accents and CJK are intact.
3. Edge cases:
   - A name starting with `=1+1` stays literal text.
   - A 40,000-character note is truncated to 32,767.
   - Ids of user B in the request export nothing of B's.
4. SQL: none (read-only feature). Check `error_tickets` for none.

## Platform and errors

**#2811 - cache failure fallback**
1. This cannot be reproduced on demand (a CF cache-engine failure).
2. Acceptance:
   - Pages load normally.
   - `TAO_cache_fallback.log` exists only if the fallback fired.
   - No new ERR "cache.ccf" tickets after deploy.
3. Static coverage: `test_2811_cache_fallback.py`.

**#2821 - root cause captured in error tickets**
1. Trigger a handled error on dev, for example an invalid date via devtools on an endpoint without a guard, or use a known error repro.
2. SQL: `SELECT root_cause_type, root_cause_file, cause_chain FROM error_tickets ORDER BY id DESC LIMIT 1;` `cause_chain` is populated and the root cause is not the generic wrapper.
3. Check: no passwords, CSRF tokens or session tokens appear in `root_cause_*` or `cause_chain`.
4. Note: the new ErrorService needs an application restart before it is used.

**#2833 - dashboard My Team panel (fixed in `67437e6a`; the only retest owed after the 2026-12-17 acceptance)**
- ERR-F7EE56EB failed in `ContactService.SELcontactdetails_24683` (dashboard "My Team", `include/qry/myteam_499_1.cfm:3`).
  `67437e6a` gives that query the same explicit datasource as `a0f00d8e` and `8e435848`.
1. Pre-check: Hostek DEV is at `67437e6a` or later (`git rev-parse HEAD` on the server).
2. As A (a user with team members), open the dashboard. Expected: the My Team panel lists the team; no error page.
3. As a user with no team members: the panel renders empty, no error.
4. Open one contact page (ContactService is shared): it renders, no Book band.
5. SQL (dev): `SELECT id, ticket_id, script_name, left(error_message, 120) FROM error_tickets WHERE created_at > <test start> ORDER BY id DESC;` gives no new rows.

**8e435848 - datasource on the ownership checks (#2827, #2825)**
- Covered by the #2827 and #2825/#2817 steps above. Contact pages and social-link edits behave exactly as before.

## Sign-off

| Ticket | Tester | Date | Pass/Fail | Notes |
|---|---|---|---|---|
| 2132 | | | | |
| 2557 | | | | |
| 2811 | | | | |
| 2817 | | | | |
| 2821 | | | | |
| 2822 | | | | |
| 2823 | | | | |
| 2825 | | | | |
| 2827 | | | | |
| 2828 | | | | |
| 2829 | | | | |
| 2830 | | | | |
| 2831 | | | | |
| 2832 | | | | |
| 2833 | | | | Targeted retest only (section above) |

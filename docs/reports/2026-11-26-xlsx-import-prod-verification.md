# XLSX import - PROD deployment verification (2026-11-26)

Repo `C:\Users\kevin\TAO\dev-subdomain`, branch `dev`, HEAD `acc48360` (clean). Read-only work only:
no deploys, no DB writes, no uploads. DB reads via the pymysql channel (egress 76.33.177.146, allowed).

## Verdicts

| Item | Status |
|---|---|
| Contact XLSX - DEV tested | YES. new_development job 62 (user 30, 2026-11-12 16:44) parsed 3 rows, 0 problems, 0 dupes, finalized 3 contacts (132574-132576). |
| Contact XLSX - PROD deployed | NOT PROVEN. No server file access this session. Last PROD runtime evidence (2026-10-13) shows the PRE-fix file. |
| Contact XLSX - PROD successful import | NONE. No PROD import_v3_jobs row since 2026-10-13. Last successful PROD xlsx import: job 35, 2026-03-24. |
| Audition XLSX - implementation | NOT REPAIRED. ajax/import-auditions/parse.cfm:314 is a bare cfspreadsheet in cfcatch type="any". No linkage probe, no LinkageError catch, no native reader. |
| Audition XLSX - runtime | FAILING ON PROD. 4 NoSuchMethodError tickets at parse.cfm:314 (2026-04-22 .. 08-27). No successful audition xlsx import ever recorded in either schema. |

## The contact fix tested on DEV

Commit `d35d1562` (2026-11-05). Unchanged through HEAD.
- `ajax/importv3/parse.cfm` - importFileSignature, excelZipReaderStatus (reflection probe for the
  commons-compress getNextEntry linkage), `cfcatch type="java.lang.LinkageError"`, readXlsxNative
  (java.util.zip + xmlParse, DOCTYPE refused, 60 MB/part guard), and a clean TAO.Import.ExcelUnreadable failure.
- `services/ErrorService.cfc` - `captureHandled()`. Only the unreadable-workbook failure path calls it,
  behind a structKeyExists(application.services, "errorService") guard. A successful parse does not need it.
- Uses existing `ContactImportV3Service.setJobStatus/logEvent` (unchanged since 2026-04).
- No JAR, library or Application.cfc change.

Why job 62 proves the new code ran: the shared CF instance still has the incompatible commons-compress.
The pre-fix file, which is the only version in the PROD folder, would have thrown NoSuchMethodError and
left the job in `parsing`. Job 62 reached `completed`, and its events record parse_completed at 16:44:13.

## PROD failure history (actorsbusinessoffice, read-only)

All tickets: java.lang.NoSuchMethodError
`org.apache.commons.compress.archivers.zip.ZipArchiveInputStream.getNextEntry()`, server app.theactorsoffice.com,
path `C:\home\theactorsoffice.com\wwwroot\app-subdomain_1.5\...`.

- Contact `/ajax/importv3/parse.cfm:265`: 05-27, 07-13, 07-23, 08-19, 08-27, 09-03, 10-13 (x5).
  The `cfspreadsheet` call sits on line 265 in the pre-fix blob d412e1b8 (`45febdd0`) and on line 287 in the fix.
  So as of 2026-10-13 PROD ran the pre-fix file.
- Audition `/ajax/import-auditions/parse.cfm:314`: 04-22, 06-26, 07-02, 07-03, 07-30, 08-27. Line 314 matches 20da4d5b = HEAD.
- Jobs left in `parsing`, never failed, error_message empty (the Error escapes cfcatch any):
  contact 39, 50, 51, 52, 54, 56, 57, 58, 59 (users 1088, 936, 142, 1102, 551). Audition 20, 21, 22 (users 917, 936, 1102).
  Not cleaned up. Any status change is a PROD write and needs a separate approval.

## Identity table (SHA-256)

The fixed parse.cfm has mixed line endings, so compare the CR-stripped hash as well as the raw one.

| File | Version | git blob | raw sha256 | CR-stripped sha256 |
|---|---|---|---|---|
| ajax/importv3/parse.cfm | FIX d35d1562 | 0ec5d9d0 | 472ae81dd0fb582a9b978e2a23632152ae5b05c5a45c8af3bb58137d779216bc | 3ae978718a65e11541f0b6c7926ae5b9f062fecf4c1dd8ffd5b5aedf73b00c8c |
| ajax/importv3/parse.cfm | PRE-fix d412e1b8 | 45febdd0 | 9d6d6fdaeb9e9be852b58071628b33427ffe8b82e8ba2b32240887e99a347630 | 7c2ce144e887f9a02290b1e9520ed800265073517df8edf8eb6205e74e5b85bd |
| services/ErrorService.cfc | FIX d35d1562 | dbbf009f | 0d805ca5b2d2f5ba52a53cc1e29a6730e43dd67fc5c2e7bcb60a6bfc9a21a813 | fc8c888f5b60cce0bb51222fd15914c7bee6c392a12e47559d3def141a6e3f3b |
| services/ErrorService.cfc | PRE c7bdde78 | c0ecad76 | 9dd79fdc648185a6cae72f975ad62804731319a6519a16d737ed882d974f3086 | 5404575153d4a91cb850644cd6743b17b76e519385c90606081067c78ca03889 |
| ajax/import-auditions/parse.cfm | HEAD 20da4d5b | 701c1668 | f3c644c4450d1b1a3f29cbfad1efc0308d71b9937eb4f878866e76bef86f4a44 | (same, LF) |

A file that matches none of these hashes is some other version. Record its hash, and do not assume which version it is.

## Command for Kevin (PROD web server, PowerShell, read-only)

```powershell
$sha = [Security.Cryptography.SHA256]::Create()
foreach ($root in "C:\home\theactorsoffice.com\wwwroot\app-subdomain_1.5","C:\home\theactorsoffice.com\wwwroot\dev-subdomain") {
  foreach ($f in "ajax\importv3\parse.cfm","services\ErrorService.cfc","ajax\import-auditions\parse.cfm") {
    $p = Join-Path $root $f
    if (Test-Path $p) {
      $b = [IO.File]::ReadAllBytes($p)
      $raw = -join ($sha.ComputeHash($b) | % { $_.ToString("x2") })
      $nocr = -join ($sha.ComputeHash([byte[]]($b | ? { $_ -ne 13 })) | % { $_.ToString("x2") })
      "{0} | {1} | raw={2} | nocr={3} | {4:yyyy-MM-dd HH:mm} | {5} bytes" -f $root.Split('\')[-1], $f, $raw, $nocr, (Get-Item $p).LastWriteTime, $b.Length
    } else { "{0} | {1} | MISSING" -f $root.Split('\')[-1], $f }
  }
}
```

If no shell is available: download these two PROD files over FTP or the Hostek file manager, read-only,
and hash them locally with `certutil -hashfile <file> SHA256`:
`app-subdomain_1.5\ajax\importv3\parse.cfm` and `app-subdomain_1.5\services\ErrorService.cfc`.
Quicker proxy: open the PROD parse.cfm and search for `readXlsxNative`. If the string is absent, the file is pre-fix.

## Next actions

1. Contact: run the hash command. If PROD shows the pre-fix hash, deploy two files: parse.cfm and
   ErrorService.cfc. That needs your deploy authorization. After the copy, clear the CF template cache,
   then run one PROD xlsx import on an internal test account and check import_v3_jobs.status = completed.
   Because DEV and PROD share one CF instance (cross-site execution), confirm the result from the ticket
   or job path, not from the HTTP status alone.
2. Audition: port the same guard into `ajax/import-auditions/parse.cfm` (G block, line 309-341):
   signature check, excelZipReaderStatus probe, LinkageError catch, readXlsxNative, clean failure.
   Better: extract the helpers from importv3/parse.cfm into one shared include so both parsers use one reader.
   Audition reads with excludeHeaderRow, so the native reader's header/data split must match the CSV branch.
   Code change: needs "commit approved", then the DEV test, then deploy.
3. Stuck `parsing` jobs (listed above): decide whether to mark them `failed`. That is a PROD write.
4. Housekeeping: 13 `*_detects_defect_at_head` regression meta-tests now fail because their baseline
   (c7bdde78) is no longer HEAD. Pin them to TAO_TEST_GIT_REV=c7bdde78 or retire them. They are not import-related.

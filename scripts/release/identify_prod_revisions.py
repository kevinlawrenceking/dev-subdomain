"""Identify which git revision each production file is, from hashes taken on the server.

Production (C:\\home\\theactorsoffice.com\\wwwroot\\app-subdomain_1.5) is a file copy, not a git
checkout, so before a release overwrites a file we must know what it replaces. Input is the
output of the PowerShell fingerprint block in
docs/runbooks/2026-12-16-release-2.1.1.0.0-prod-deploy.md: one line per file,

    <relative\\path>  <sha256 of the file with CR bytes removed, >= 16 hex chars>
    <relative\\path>  MISSING

Usage:  python -I scripts/release/identify_prod_revisions.py prod_hashes.txt [--release REV]

For every file it walks that file's git history (all commits touching it, newest first) and
reports the matching commit, how many commits behind the release revision it is, and a verdict:
  RELEASE   prod already has the release content
  BASE      prod = the pre-release revision (acc48360); a straight copy ships only this release
  OLDER     prod matches an older revision; a straight copy ALSO ships the listed commits
  UNKNOWN   no committed revision matches (hand-edited on prod); do not overwrite, diff first
  MISSING   file absent on prod; new file, or a prerequisite that was never deployed
Read-only: runs git only.
"""
import argparse
import hashlib
import subprocess
import sys

BASE = "acc48360"


def git(*args):
    return subprocess.run(["git"] + list(args), capture_output=True, check=False).stdout


def blob_hash(rev, path):
    data = git("show", "%s:%s" % (rev, path))
    return hashlib.sha256(data.replace(b"\r", b"")).hexdigest() if data else None


def variant_hash(rev):
    """Hash of the production variant of include/contact_info.cfm built from revision rev
    (None when the builder refuses that revision, e.g. before the Book gate existed)."""
    import importlib.util
    import os
    here = os.path.dirname(os.path.abspath(__file__))
    spec = importlib.util.spec_from_file_location("bcip", os.path.join(here, "build_contact_info_prod.py"))
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    try:
        data = mod.build(git("show", "%s:%s" % (rev, mod.DEV_REL)).decode("utf-8")).encode("utf-8")
    except Exception:
        return None
    return hashlib.sha256(data.replace(b"\r", b"")).hexdigest()


def history(path, release):
    out = git("log", "--format=%h %ad %s", "--date=short", release, "--", path).decode("utf-8", "replace")
    return [line.split(" ", 2) for line in out.splitlines() if line.strip()]


def main(argv=None):
    ap = argparse.ArgumentParser()
    ap.add_argument("hashes")
    ap.add_argument("--release", default="HEAD")
    args = ap.parse_args(argv)

    rows = []
    with open(args.hashes, encoding="utf-8-sig") as fh:
        for raw in fh:
            parts = raw.split()
            if len(parts) < 2 or parts[0].startswith("#"):
                continue
            path, value = parts[0].replace("\\", "/"), parts[1].lower()
            is_variant = path == "include/contact_info.cfm"
            note = ""
            if value == "missing":
                rows.append((path, "MISSING", "", note))
                continue
            commits = history(path, args.release)
            base_hash = blob_hash(BASE, path)
            found = None
            for idx, (sha, date, subject) in enumerate(commits):
                h = blob_hash(sha, path)
                if h and h.startswith(value[:16]):
                    found = (idx, sha, date, subject)
                    break
                if is_variant:
                    vh = variant_hash(sha)
                    if vh and vh.startswith(value[:16]):
                        found = (idx, sha, date, subject)
                        note = " [generated prod variant of this revision]"
                        break
            if not found and is_variant:
                note = (" [a hand-made variant matches no generated build; diff it against"
                        " build_contact_info_prod.py output before replacing]")
            if not found:
                rows.append((path, "UNKNOWN", "", note))
                continue
            idx, sha, date, subject = found
            if idx == 0:
                verdict = "RELEASE"
            elif base_hash and base_hash.startswith(value[:16]):
                verdict = "BASE"
            else:
                verdict = "OLDER"
            between = commits[:idx]
            detail = "%s %s %s" % (sha, date, subject[:60])
            if verdict == "OLDER":
                detail += "\n      a straight copy also ships: " + "; ".join(
                    "%s %s" % (c[0], c[2][:50]) for c in between)
            rows.append((path, verdict, detail, note))

    width = max(len(r[0]) for r in rows) if rows else 10
    for path, verdict, detail, note in rows:
        print("%-*s  %-8s %s%s" % (width, path, verdict, detail, note))
    bad = [r for r in rows if r[1] in ("UNKNOWN", "OLDER")]
    print("\n%d files, %d need review before copy (OLDER/UNKNOWN)" % (len(rows), len(bad)))
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main())

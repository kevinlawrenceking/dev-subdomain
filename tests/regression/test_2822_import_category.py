"""Ticket 2822: audition import category text -> subcategory resolution."""
import re
import unittest

from _tao import cf_function, src

SVC = "services/AuditionImportService.cfc"

# Active category / subcategory pairs (prod and dev agree, read 2026-12-03), in audsubcatid order.
PAIRS = [
    ("Film", "Indie Feature", 1), ("Film", "Studio Feature", 2), ("Film", "Short", 3), ("Film", "Documentary", 4),
    ("Film", "Reading", 5), ("Film", "Other", 6),
    ("TV", "One Hour", 7), ("TV", "Half Hour", 8), ("TV", "Pilot", 9), ("TV", "Reading", 10), ("TV", "Other", 11),
    ("Theater", "Broadway", 12), ("Theater", "Regional", 15), ("Theater", "Other", 21),
    ("Musical Theater", "Broadway", 22), ("Musical Theater", "Regional", 25), ("Musical Theater", "Other", 31),
    ("VO", "Animation", 32), ("VO", "Documentary", 37), ("VO", "Commercial", 39), ("VO", "Other", 59),
    ("Commercial", "National", 45), ("Commercial", "Regional", 46), ("Commercial", "Host", 51), ("Commercial", "Other", 60),
    ("New Media", "Internet", 53), ("New Media", "Web Series", 54), ("New Media", "Other", 55),
]
ALIASES = {"tv": "television,tele", "theater": "theatre", "musicaltheater": "musicaltheatre,musical",
           "vo": "voiceover,voice", "film": "movie,films", "commercial": "commercials"}


def key(text):
    return re.sub(r"[^a-z0-9]", "", text.strip().lower())


def resolve(text):
    """Python mirror of resolveCategoryToSubCatId."""
    raw = key(text)
    if not raw:
        return 0
    other, sub_id, sub_hits = 0, 0, 0
    for cat, sub, sid in PAIRS:
        ck0, sk = key(cat), key(sub)
        for ck in [ck0] + (ALIASES[ck0].split(",") if ck0 in ALIASES else []):
            if raw == ck + sk:
                return sid
            if raw == ck and sk == "other":
                other = sid
        if raw == sk and sk != "other":
            sub_hits += 1
            sub_id = sid
    if other:
        return other
    return sub_id if sub_hits == 1 else 0


class ResolverBehaviour(unittest.TestCase):
    def test_recognised(self):
        cases = {
            "TV - One Hour": 7, "tv - one hour": 7, "TV-One Hour": 7, "TV / one hour": 7,
            "TV – one hour": 7,      # en dash (Excel autocorrect)
            "tv � one hour": 7,      # the exact value staged from the tester's file on 2026-12-03
            "film � other": 6, "Television - Pilot": 9, "Commercial-Host": 51,
            "Musical Theatre - Broadway": 22, "Voiceover - Animation": 32, "New Media - Web Series": 54,
        }
        for text, want in cases.items():
            with self.subTest(text=ascii(text)):
                self.assertEqual(resolve(text), want)

    def test_category_alone_goes_to_other_not_first_subcategory(self):
        for text, want in {"TV": 11, "tv": 11, "Television": 11, "Film": 6, "Commercial": 60, "Theater": 21,
                           "Musical Theater": 31, "VO": 59, "new Media": 55}.items():
            with self.subTest(text=text):
                self.assertEqual(resolve(text), want)

    def test_unique_subcategory_alone(self):
        self.assertEqual(resolve("Pilot"), 9)
        self.assertEqual(resolve("Web Series"), 54)

    def test_blank_invalid_and_ambiguous_are_not_guessed(self):
        for text in ("", "   ", "Podcast", "Contemporary, Satire", "Regional", "Documentary", "Reading", "Other",
                     "TV - Bogus", "a"):
            with self.subTest(text=text):
                self.assertEqual(resolve(text), 0)


class SourceMatchesMirror(unittest.TestCase):
    def test_resolver_shape(self):
        body = src(SVC)
        fn = body[body.index("public numeric function resolveCategoryToSubCatId"):body.index("public string function missingCategoryMessage")]
        self.assertIn('reReplace(lcase(trim(arguments.text)), "[^a-z0-9]", "", "all")', body)
        self.assertIn("if (rawKey eq (ck & subKey)) return row.audsubcatid;", fn)
        self.assertIn('if (rawKey eq ck and subKey eq "other") otherIdForCategory = row.audsubcatid;', fn)
        self.assertIn('if (rawKey eq subKey and subKey neq "other")', fn)
        self.assertIn("if (subOnlyHits eq 1) return subOnlyId;", fn)
        self.assertNotIn("LIKE", fn)                      # the guess-anything fuzzy match is gone
        self.assertEqual(fn.count("queryExecute("), 1)
        self.assertIn("c.isdeleted = 0 AND s.isdeleted = 0", fn)
        for k, v in ALIASES.items():
            self.assertIn('"%s": "%s"' % (k, v), fn)

    def test_unrecognised_text_gets_its_own_message_in_preview_and_review(self):
        body = src(SVC)
        self.assertIn("was not recognised. Choose a category.", body)
        self.assertIn('if (!len(typed)) return "Audition category is required";', body)
        self.assertIn("missingCategoryMessage(qTypedCat.recordCount ? qTypedCat.normalized_value : \"\")", body)
        self.assertIn("variables.audService.missingCategoryMessage(", src("ajax/import-auditions/recompute.cfm"))

    def test_preview_and_final_write_use_the_same_resolver(self):
        self.assertIn("variables.audService.resolveCategoryToSubCatId(variables.rowData.category)",
                      src("ajax/import-auditions/recompute.cfm"))
        fin = cf_function  # noqa: F841 (service is cfscript; check by text)
        body = src(SVC)
        self.assertIn("audSubCatId = resolveCategoryToSubCatId(audData.category);", body)
        self.assertIn("if (len(trim(audData.audsubcatid)) and val(audData.audsubcatid) gt 0) {", body)

    def test_fixture_rows(self):
        import csv, io
        rows = list(csv.DictReader(io.StringIO(src("tests/fixtures/import/t2822_category.csv"))))
        self.assertEqual([resolve(r["category"]) for r in rows], [7, 11, 0, 0, 0])


if __name__ == "__main__":
    unittest.main()

"""Ticket 2822: linked Category / Subcategory selects on the audition import review grid."""
import json
import os
import shutil
import subprocess
import unittest

from _tao import REPO, src

SVC = "services/AuditionImportService.cfc"
JS = "app/assets/js/audition-import.js"
RECOMPUTE = "ajax/import-auditions/recompute.cfm"
PAGE = "include/import-auditions.cfm"
HARNESS = os.path.join(REPO, "tests", "regression", "js", "t2822_linked_selects.js")

# (audcatid, category, audsubcatid, subcategory); ids as in test_2822 PAIRS, audcatid illustrative.
PAIRS = [
    (1, "Film", 1, "Indie Feature"), (1, "Film", 3, "Short"), (1, "Film", 6, "Other"),
    (2, "TV", 7, "One Hour"), (2, "TV", 9, "Pilot"), (2, "TV", 11, "Other"),
    (3, "Theater", 15, "Regional"), (3, "Theater", 21, "Other"),
    (6, "Commercial", 46, "Regional"), (6, "Commercial", 60, "Other"),
]
ACTIVE_CATS = {p[0] for p in PAIRS} | {8}          # 8: an active category with no subcategory rows here
CAT_OF_SUB = {p[2]: p[0] for p in PAIRS}


def validate_pair(audcatid=0, audsubcatid=0):
    """Python mirror of validateCategoryPair. Returns (valid, code, audcatid, audsubcatid)."""
    cat = int(audcatid) if audcatid > 0 else 0
    sub = int(audsubcatid) if audsubcatid > 0 else 0
    if sub > 0:
        if sub not in CAT_OF_SUB:
            return (False, "INVALID_SUBCATEGORY", cat, sub)
        if cat > 0 and cat != CAT_OF_SUB[sub]:
            return (False, "CATEGORY_MISMATCH", cat, sub)
        return (True, "", CAT_OF_SUB[sub], sub)
    if cat > 0 and cat not in ACTIVE_CATS:
        return (False, "INVALID_CATEGORY", cat, sub)
    return (True, "", cat, sub)


def fn(body, start, end):
    return body[body.index(start):body.index(end)]


class PairValidationBehaviour(unittest.TestCase):
    def test_compatible_pairs_are_accepted(self):
        for cat, _, sub, _ in PAIRS:
            self.assertEqual(validate_pair(cat, sub), (True, "", cat, sub))

    def test_subcategory_alone_reports_its_own_category(self):
        self.assertEqual(validate_pair(0, 7), (True, "", 2, 7))
        self.assertEqual(validate_pair(0, 46), (True, "", 6, 46))

    def test_subcategory_of_another_category_is_rejected(self):
        # "Regional" and "Other" exist under several categories with different ids.
        for cat, sub in ((1, 7), (2, 6), (3, 46), (6, 15), (1, 11)):
            self.assertEqual(validate_pair(cat, sub)[:2], (False, "CATEGORY_MISMATCH"))

    def test_unknown_ids_are_rejected(self):
        self.assertEqual(validate_pair(2, 9999)[:2], (False, "INVALID_SUBCATEGORY"))
        self.assertEqual(validate_pair(0, 9999)[:2], (False, "INVALID_SUBCATEGORY"))
        self.assertEqual(validate_pair(999, 0)[:2], (False, "INVALID_CATEGORY"))

    def test_category_alone_and_cleared_selection_are_valid(self):
        self.assertEqual(validate_pair(2, 0), (True, "", 2, 0))
        self.assertEqual(validate_pair(0, 0), (True, "", 0, 0))
        self.assertEqual(validate_pair(-1, -5), (True, "", 0, 0))


class ServiceSource(unittest.TestCase):
    def setUp(self):
        self.body = src(SVC)

    def test_validator_matches_mirror(self):
        f = fn(self.body, "public struct function validateCategoryPair", "public string function missingSubcategoryMessage")
        self.assertIn("WHERE s.audsubcatid = :id AND c.isdeleted = 0 AND s.isdeleted = 0", f)
        self.assertIn("INNER JOIN audcategories c ON c.audcatid = s.audcatid", f)
        self.assertIn("if (res.audcatid gt 0 and res.audcatid neq qSub.audcatid) {", f)
        self.assertIn("res.audcatid = qSub.audcatid;", f)
        self.assertIn("WHERE c.audcatid = :id AND c.isdeleted = 0", f)
        for code in ("INVALID_SUBCATEGORY", "CATEGORY_MISMATCH", "INVALID_CATEGORY"):
            self.assertIn('res.code = "%s";' % code, f)
        self.assertEqual(f.count('cfsqltype: "cf_sql_integer"'), 2)      # both lookups are bound

    def test_update_validates_the_pair_before_any_write(self):
        f = fn(self.body, "public struct function updateRowFacts", "public struct function finalizeJob")
        check = f.index("var pairCheck = validateCategoryPair(reqCatId, reqSubId);")
        reject = f.index('return fail(code = "VALIDATION_ERROR", message = pairCheck.message')
        loop = f.index("for (var fieldName in fieldsToWrite) {")
        first_write = f.index("INSERT INTO import_auditions_facts")
        self.assertLess(check, reject)
        self.assertLess(reject, loop)
        self.assertLess(loop, first_write)
        # Non-numeric ids never reach val().
        self.assertIn('not reFind("^[0-9]{1,9}$", reqSubText)', f)
        # What is stored is the validator's answer, not the raw request.
        self.assertIn('fieldsToWrite["audcatid"] = pairCheck.audcatid gt 0 ? toString(pairCheck.audcatid) : "";', f)
        self.assertIn('fieldsToWrite["audsubcatid"] = pairCheck.audsubcatid gt 0 ? toString(pairCheck.audsubcatid) : "";', f)

    def test_any_active_subcategory_is_allowed_in_the_grid(self):
        f = fn(self.body, "public struct function updateRowFacts", "public struct function finalizeJob")
        self.assertNotIn("s.audsubcatname = 'Other'", f)                 # was: "Other" subcategories only
        self.assertIn('case "audcatid":', f)

    def test_category_sent_alone_clears_an_incompatible_stored_subcategory(self):
        f = fn(self.body, "public struct function updateRowFacts", "public struct function finalizeJob")
        self.assertIn('if (!structKeyExists(fieldsToWrite, "audsubcatid") and reqCatId gt 0) {', f)
        self.assertIn("var storedPairCheck = validateCategoryPair(reqCatId, storedSubId);", f)
        self.assertIn("if (storedPairCheck.valid) reqSubId = storedSubId;", f)

    def test_dropdowns_outrank_category_text_and_pending_subcategory_has_its_own_message(self):
        f = fn(self.body, "public struct function updateRowFacts", "public struct function finalizeJob")
        self.assertIn("if (len(normalizedVal) and not categoryPairInRequest) {", f)
        self.assertIn('if (val(getRowFactValue(arguments.row_id, "audcatid")) gt 0) {', f)
        self.assertIn("missingCatMsg = missingSubcategoryMessage();", f)
        self.assertIn('return "Subcategory is required";', self.body)

    def test_finalize_validates_the_pair_before_creating_the_audition(self):
        f = fn(self.body, "private struct function processRowForImport", "private void function recordRowResult")
        self.assertIn('"audsubcatid": "", "audcatid": ""', f)
        check = f.index("var finalPairCheck = validateCategoryPair(val(audData.audcatid), audSubCatId);")
        insert = f.index("INSERT INTO audprojects")
        self.assertLess(check, insert)
        guard = f[check:insert]
        self.assertIn("if (!finalPairCheck.valid) {", guard)
        self.assertIn('action_taken = "failed", error_code = finalPairCheck.code', guard)
        self.assertIn('return { "success": false, "code": finalPairCheck.code', guard)
        self.assertIn('audSubCatID: { value: audSubCatId, cfsqltype: "cf_sql_integer" }', f)   # the selection is what is written

    def test_options_endpoint_returns_subcategories_with_their_category(self):
        f = fn(self.body, "public struct function getCategoryOptions", "public struct function validateCategoryPair")
        self.assertIn("SELECT s.audsubcatid, s.audsubcatname, s.audcatid", f)
        self.assertIn("WHERE c.isdeleted = 0 AND s.isdeleted = 0", f)
        self.assertIn('return ok(data = { "options": options, "subcategories": subcategories });', f)
        self.assertIn("getCategoryOptions()", src("ajax/import-auditions/categories.cfm"))

    def test_bulk_set_keeps_category_in_step(self):
        f = fn(self.body, "public struct function bulkSetCategory", "public struct function undoImportedRow")
        self.assertIn('upsertRowFact(row.row_id, "audcatid", qValid.audcatid);', f)

    def test_2822_normalization_is_untouched(self):
        f = fn(self.body, "public numeric function resolveCategoryToSubCatId", "public string function missingCategoryMessage")
        self.assertIn("if (rawKey eq (ck & subKey)) return row.audsubcatid;", f)
        self.assertIn('if (rawKey eq ck and subKey eq "other") otherIdForCategory = row.audsubcatid;', f)
        self.assertIn("if (subOnlyHits eq 1) return subOnlyId;", f)
        self.assertIn("audSubCatId = resolveCategoryToSubCatId(audData.category);", self.body)
        self.assertIn("if (len(trim(audData.audsubcatid)) and val(audData.audsubcatid) gt 0) {", self.body)


class RecomputeSource(unittest.TestCase):
    def test_refresh_validation_does_not_undo_a_chosen_category(self):
        body = src(RECOMPUTE)
        self.assertIn('variables.explicitCatId = structKeyExists(variables.rowData, "audcatid") ? val(variables.rowData.audcatid) : 0', body)
        self.assertIn("not variables.hasAudSubCatId and variables.explicitCatId lte 0 and structKeyExists(variables.rowData, \"category\")", body)
        self.assertIn("variables.explicitCatId gt 0 ? variables.audService.missingSubcategoryMessage() : variables.audService.missingCategoryMessage(", body)
        # 2822: the import-time resolver is still the one used for preselection.
        self.assertIn("variables.audService.resolveCategoryToSubCatId(variables.rowData.category)", body)


class PageAndScriptSource(unittest.TestCase):
    def test_grid_has_a_subcategory_column(self):
        page = src(PAGE)
        self.assertIn('<th width="140">Subcategory</th>', page)
        self.assertNotIn('colspan="9"', page)
        self.assertNotIn('colspan="9"', src(JS))

    def test_script_reuses_the_standard_forms_chained_select(self):
        js = src(JS)
        self.assertIn("$sub.chained($cat);", js)                                   # same plugin as catupdateform.cfm
        self.assertIn("url: '/app/assets/js/jquery.chained.js'", js)
        self.assertIn("data-chained=\"' + catId + '\"", js)                        # same option markup
        self.assertIn('data-chained="#audsubcategories_sel.audcatid#"', src("include/catupdateform.cfm"))
        self.assertIn("fields: { audcatid: catVal, audsubcatid: subVal }", js)
        self.assertIn("audsubcatid: { type: 'subcategory_select', label: 'Subcategory', group: 'project' }", js)
        self.assertNotIn("getCategoryNameById", js)


def _node_with_jsdom():
    """Return (node, env) when node can resolve jsdom, else None."""
    node = shutil.which("node")
    if not node:
        return None
    env = dict(os.environ)
    extra = [os.environ.get("TAO_NODE_MODULES", ""), os.path.join(REPO, "tests", "regression", "js", "node_modules")]
    env["NODE_PATH"] = os.pathsep.join([p for p in extra + [env.get("NODE_PATH", "")] if p])
    try:
        ok = subprocess.run([node, "-e", "require('jsdom')"], env=env, capture_output=True, timeout=60).returncode == 0
    except Exception:
        ok = False
    return (node, env) if ok else None


@unittest.skipUnless(_node_with_jsdom(), "node + jsdom not available (set TAO_NODE_MODULES to a node_modules that has jsdom)")
class LinkedSelectsInTheBrowserDom(unittest.TestCase):
    """Runs the real audition-import.js against the repo's jQuery in jsdom."""

    def run_mode(self, mode):
        node, env = _node_with_jsdom()
        out = subprocess.run([node, HARNESS, REPO, mode], env=env, capture_output=True, timeout=120)
        lines = out.stdout.decode("utf-8", "replace").strip().splitlines()
        self.assertTrue(lines, out.stderr.decode("utf-8", "replace")[-2000:])
        result = json.loads(lines[-1])
        self.assertTrue(result.get("ok"), result.get("error"))
        self.assertGreaterEqual(result["checks"], 37)

    def test_with_the_chained_plugin(self):
        self.run_mode("plugin")

    def test_with_the_builtin_fallback(self):
        self.run_mode("fallback")


if __name__ == "__main__":
    unittest.main()

"""Ticket 2132: Pay Rate saves with Income Type blank; a failed save keeps the modal open."""
import re
import unittest

from _tao import cf_function, src

FORM = "include/remote_aud_project_update.cfm"
HANDLER = "include/remote_aud_project_update2.cfm"
DEFAULTS = "include/qry/audprojects_ins_401_1.cfm"
MONEY = r"^[0-9]{1,14}(\.[0-9]{1,2})?$"


class ProjectUpdateSave(unittest.TestCase):
    def test_payrate_write_is_independent_of_income_type(self):
        body = cf_function(src("services/AuditionProjectService.cfc"), "UPDaudprojects_24586")
        m = re.search(r'<cfif len\(trim\(arguments\.new_payrate\)\)>\s*payrate = <cfqueryparam([^>]*)>', body)
        self.assertIsNotNone(m)
        self.assertIn('scale="2"', m.group(1))
        self.assertIn('cfsqltype="CF_SQL_DECIMAL"', m.group(1))

    def test_blank_income_type_is_never_forced_to_w2(self):
        self.assertNotIn("new_incometypeid = 1>", src(DEFAULTS))
        self.assertIn("<cfset new_incometypeid = -1>", src(DEFAULTS))
        body = cf_function(src("services/AuditionProjectService.cfc"), "UPDaudprojects_24586")
        self.assertIn('name="new_incometypeid" type="numeric" required="false" default="-1"', body)
        # 0 is the real "Unknown" row, so it must be writable; -1 means leave unchanged.
        self.assertIn("arguments.new_incometypeid GTE 0", body)

    def test_handler_guards_run_before_any_write(self):
        h = src(HANDLER)
        self.assertIn('lcase(cgi.HTTP_X_REQUESTED_WITH) EQ "xmlhttprequest"', h)
        first_write = h.index("<cftransaction>")
        for guard in ('structKeyExists(session, "userid")', "saveErrors[", "p.userid = <cfqueryparam",
                      "val(ownedProject.roleRows) EQ 0"):
            self.assertLess(h.index(guard), first_write, guard)
        # ownership uses the session user only, for AJAX and plain POST alike
        owner = h[h.index('<cfquery name="ownedProject"'):h.index("</cfquery>", h.index('<cfquery name="ownedProject"'))]
        self.assertIn("val(session.userid)", owner)
        self.assertNotIn("form.", owner)
        self.assertNotIn("isAjaxSave", h[:first_write].split("<!--- 1. Session --->")[1])

    def test_all_writes_and_readback_share_one_transaction(self):
        h = src(HANDLER)
        tx = h[h.index("<cftransaction>"):h.index("</cftransaction>")]
        for inside in ("insert_277_1.cfm", "insert_277_2.cfm", "audcontacts_auditions_xref_ins.cfm",
                       "del_277_4.cfm", "audprojects_upd.cfm", '<cfquery name="savedRole"',
                       'cfthrow type="TAO.ProjectUpdate.PayrateMismatch"'):
            self.assertIn(inside, tx, inside)
        self.assertNotIn("<cfcatch", tx)      # nothing swallows an error inside the transaction
        self.assertEqual(h.count("<cftransaction"), 1)
        self.assertEqual(h.count("audprojects_upd.cfm"), 1)

    def test_responses_for_both_submission_paths(self):
        h = src(HANDLER)
        for key in ('"success"', '"message"', '"errors"', '"data"', '"redirect"'):
            self.assertIn(key, h)
        self.assertIn('captureHandled(cfcatch, "project-update-save")', h)
        plain = h[h.index("<!--- Plain POST"):]
        self.assertIn("Your changes were not saved", plain)
        self.assertIn("encodeForHTML(saveMessage)", plain)
        self.assertTrue(h.rstrip().endswith('<cflocation url="#returnurl#" />'))
        # the redirect is only reachable after the refusal branches have aborted
        self.assertLess(h.rindex("<cfabort />"), h.rindex("<cflocation"))

    def test_money_pattern_matches_handler_and_accepts_125_50(self):
        self.assertEqual(src(HANDLER).count('reFind("' + MONEY + '"'), 3)
        for ok in ("125.50", "125.5", "125", "0.05"):
            self.assertTrue(re.match(MONEY, ok), ok)
        for bad in ("125.505", "1,250.50", "abc", "-5", "12.", ".5"):
            self.assertFalse(re.match(MONEY, bad), bad)

    def test_modal_submits_by_ajax_and_keeps_input_on_failure(self):
        f = src(FORM)
        self.assertIn("js-project-update-error", f)
        script = f[f.index("submit.taoProjectUpdate"):]
        self.assertIn("e.preventDefault();", script)
        self.assertIn("$form.serialize()", script)
        self.assertIn("window.location.assign(res.data.redirect)", script)
        fail = script[script.index(".fail("):script.index(".always(")]
        for forbidden in ("reset(", ".modal('hide')", '.modal("hide")', "location", ".val("):
            self.assertNotIn(forbidden, fail)
        self.assertIn("showError(", fail)

    def test_income_type_select_offers_the_blank_unknown_row(self):
        f = src(FORM)
        self.assertIn('<option value="#incometypes_sel.id#"', f)
        self.assertNotIn('name="new_incometypeid" class="form-control" required', f)


if __name__ == "__main__":
    unittest.main()

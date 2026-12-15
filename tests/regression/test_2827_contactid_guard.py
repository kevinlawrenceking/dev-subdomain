"""Ticket 2827: "Variable CONTACTID is undefined" at contact_info.cfm:126 on production
(/app/contact/?contactid=157718, a valid contact of the requesting user 1117).

The DEV code cannot produce that error deterministically: pgload.cfm cfparams contactid before
contact_info.cfm, so the bare lookup finds url.contactid or the default 0. The production stack
(app-subdomain_1.5) matches DEV line for line. The cause is therefore unconfirmed; the fix is
defensive only:
  - contactid is read explicitly (variables, then url, then form), not by implicit scope search;
  - the exact 2827 signature is logged if it recurs, to confirm the cause;
  - the page needs a numeric id of an existing contact owned by the signed-in user
    (administrators excepted); otherwise it shows "Relationship not found" inside the normal
    layout. No exception, no redirect.
"""
import re
import unittest

from _tao import src, strip_cf_comments, cf_function, cfqueries, unparameterized_hashes, \
    cfsql_to_driver, skip_without_db, dev_ro

ID_RX = re.compile(r"^[0-9]{1,10}$")


def resolve(variables=None, url=None, form=None):
    """Python mirror of the guard's contactid resolution in contact_info.cfm."""
    v = (variables or {}).get("contactid")
    if v is not None and ID_RX.match(str(v).strip()) and int(str(v).strip()) > 0:
        return str(v).strip(), "variables"
    for name, scope in (("url", url or {}), ("form", form or {})):
        val = str(scope.get("contactid", "")).strip()
        if val:
            return val, name
    return "", ""


def problem(resolved, owner, session_userid, is_admin=False):
    if not ID_RX.match(resolved) or int(resolved) == 0:
        return "invalid"
    if owner == 0:
        return "missing"
    if owner != session_userid and not is_admin:
        return "not owner"
    return ""


class Resolution(unittest.TestCase):
    def test_production_case_resolves_from_the_url(self):
        # pgload's cfparam default (0) or nothing in variables: the explicit url read wins.
        self.assertEqual(resolve({"contactid": "0"}, {"contactid": "157718"}), ("157718", "url"))
        self.assertEqual(resolve({}, {"contactid": "157718"}), ("157718", "url"))
        self.assertEqual(problem("157718", owner=1117, session_userid=1117), "")

    def test_explicit_page_value_wins(self):
        self.assertEqual(resolve({"contactid": 42}, {"contactid": "7"}), ("42", "variables"))

    def test_form_fallback(self):
        self.assertEqual(resolve({}, {"contactid": ""}, {"contactid": "9"}), ("9", "form"))

    def test_bad_input_is_a_message_not_an_exception(self):
        for raw in ("", "abc", "12abc", "-5", "0", "1 OR 1=1", "12345678901"):
            r, _ = resolve({}, {"contactid": raw})
            self.assertEqual(problem(r, owner=1, session_userid=1), "invalid", raw)

    def test_ownership(self):
        self.assertEqual(problem("5", owner=0, session_userid=1), "missing")
        self.assertEqual(problem("5", owner=2, session_userid=1), "not owner")
        self.assertEqual(problem("5", owner=2, session_userid=1, is_admin=True), "")


class GuardSource(unittest.TestCase):
    def setUp(self):
        self.raw = src("include/contact_info.cfm")
        self.code = strip_cf_comments(self.raw)
        start = self.code.index('<cfset contactIdSource = "" />')
        self.guard = self.code[start:self.code.index("<cfset currentid = contactid />")]

    def test_guard_runs_before_the_failing_line(self):
        self.assertIn("<cfset contactid = val(resolvedContactId) />", self.guard)
        self.assertLess(self.code.index('<cfset contactIdSource = "" />'),
                        self.code.index("<cfset currentid = contactid />"))

    def test_reads_scopes_explicitly_in_order(self):
        g = self.guard
        i_var = g.index('structKeyExists(variables, "contactid")')
        i_url = g.index('structKeyExists(url, "contactid")')
        i_form = g.index('structKeyExists(form, "contactid")')
        self.assertTrue(i_var < i_url < i_form)
        self.assertIn('reFind("^[0-9]{1,10}$", resolvedContactId)', g)

    def test_logs_the_2827_signature(self):
        self.assertIn('<cfif NOT isDefined("contactid") AND contactIdSource EQ "url">', self.guard)
        self.assertIn("2827 signature: bare contactid undefined", self.guard)

    def test_ownership_with_admin_exception(self):
        g = self.guard
        self.assertIn('request.svc("ContactService").getContactOwnerId(contactid = val(resolvedContactId))', g)
        self.assertIn("contactOwnerId NEQ val(session.userid) AND NOT contactViewerIsAdmin", g)
        self.assertIn('listFindNoCase("Admin,Administrator", session.userrole)', g)

    def test_message_not_redirect_and_layout_survives(self):
        g = self.guard
        self.assertIn("Relationship not found", g)
        self.assertNotIn("<cflocation", g)
        self.assertNotIn("<cfabort", g)
        self.assertNotIn("<cfexit", g)
        self.assertNotIn("<cfthrow", g)
        # The rest of the page is the cfelse branch, closed at the end of the file.
        self.assertIn("<cfelse>", g)
        self.assertTrue(self.code.rstrip().endswith("</cfif>"))
        tail = self.code[self.code.rindex('<cfinclude template="/include/email_options_modal.cfm" />'):]
        self.assertEqual(tail.split("/>", 1)[1].strip(), "</cfif>")

    def test_block_tags_balance(self):
        for tag in ("cfif", "cfoutput", "cfloop", "cfsavecontent"):
            opened = len(re.findall(r"<%s\b(?![^>]*/>)" % tag, self.code, flags=re.I))
            closed = len(re.findall(r"</%s\s*>" % tag, self.code, flags=re.I))
            self.assertEqual(opened, closed, tag)

    def test_pgload_still_defaults_contactid(self):
        self.assertIn('<cfparam name="contactid" default="0" />', src("include/pgload.cfm"))


class OwnerLookup(unittest.TestCase):
    def setUp(self):
        self.fn = cf_function(src("services/ContactService.cfc"), "getContactOwnerId")

    def test_parameterized_against_the_live_contact_view(self):
        q = [body for _, body in cfqueries(self.fn)]
        self.assertEqual(len(q), 1)
        self.assertEqual(unparameterized_hashes(q[0]), [])
        self.assertIn("FROM contactdetails", q[0])
        self.assertIn("<cfreturn local.qOwner.recordcount ? val(local.qOwner.userid) : 0>", self.fn)

    @skip_without_db
    def test_returns_owner_and_nothing_for_deleted(self):
        sql = cfsql_to_driver([body for _, body in cfqueries(self.fn)][0])
        with dev_ro() as cur:
            cur.execute("SELECT contactid AS cid, userid AS uid FROM contactdetails ORDER BY contactid DESC LIMIT 1")
            live = cur.fetchone()
            cur.execute(sql, {"contactid": live["cid"]})
            self.assertEqual(list(cur.fetchone().values())[0], live["uid"])
            cur.execute("SELECT contactid AS cid FROM contactdetails_tbl WHERE IsDeleted = 1 LIMIT 1")
            deleted = cur.fetchone()
            if deleted:
                cur.execute(sql, {"contactid": deleted["cid"]})
                self.assertIsNone(cur.fetchone())
            cur.execute(sql, {"contactid": 0})
            self.assertIsNone(cur.fetchone())


if __name__ == "__main__":
    unittest.main()

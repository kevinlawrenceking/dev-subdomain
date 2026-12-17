"""2026-12-03 (ERR-5CCAEA7A): root-cause capture repair + explicit datasource on three queries."""
import re
import unittest

from _tao import cf_function, rev_src, src

SVC = "services/ErrorService.cfc"
DS_ATTR = ("datasource=\"#(structKeyExists(request, 'dsn') AND len(request.dsn)) "
           "? request.dsn : application.dsn#\"")

# (file, function, text that must appear in the statement that carries the datasource)
CONTAINED = [
    ("services/AuditionRoleTypeService.cfc", "SELaudroletypes", "FROM audroletypes"),
    ("services/ContactService.cfc", "SELcontactdetails_24515", "audcontacts_auditions_xref"),
    ("services/TicketService.cfc", "SELtickets_24473", "taoversions v"),
]


def scrub(text):
    """Python mirror of the two regex passes in ErrorService.scrubSecrets."""
    text = re.sub(
        r"""(\w*(password|passwd|pwd|token|csrf|secret|creditcard|ssn|api[_-]?key)\w*["']?[ \t]*[=:][ \t]*["']?)"""
        r"""[^ \t\r\n"',;&)}\]]+""",
        r"\1[REDACTED]", text, flags=re.I)
    return re.sub(r"""(authorization["']?[ \t]*[=:][ \t]*["']?)[^\r\n"']+""", r"\1[REDACTED]", text, flags=re.I)


class CauseChainStatic(unittest.TestCase):
    def test_java_null_cause_never_assigned_directly(self):
        body = cf_function(src(SVC), "unwrapCauseChain")
        # The bug: "x = current.getCause()" undefines x when the chain ends (Java null).
        code = "\n".join(ln for ln in body.splitlines() if not ln.strip().startswith("//"))
        self.assertNotIn("nextCause = current.getCause()", code)
        self.assertNotIn("current = arguments.exception.getCause()", code)
        self.assertIn("local.javaCause = current.getCause();", body)
        self.assertIn("if (NOT isNull(local.javaCause)) { nextCause = local.javaCause; }", body)
        self.assertIn("if (NOT isNull(local.seedCause)) { current = local.seedCause; }", body)

    def test_partial_chain_survives_a_failure(self):
        body = cf_function(src(SVC), "unwrapCauseChain")
        tail = body[body.rindex("} catch (any e) {"):]
        self.assertIn("result.root       = deepest;", tail)
        self.assertIn("return result;", tail)

    def test_no_nested_cause_falls_back_to_outer_exception(self):
        body = cf_function(src(SVC), "buildDiagnostics")
        self.assertIn("if (causeData.chainCount EQ 0) {", body)
        self.assertIn("diag.rootCauseType    = diag.errorType;", body)
        self.assertIn("arguments.exception.tagContext[1]", body)

    def test_nested_java_cause_gets_outer_file_and_line(self):
        body = cf_function(src(SVC), "buildDiagnostics")
        self.assertIn("causeData.chainCount GT 0 AND (NOT len(diag.rootCauseFile)", body)
        self.assertIn("outerFrame.template", body)

    def test_new_fields_are_scrubbed_and_carry_no_form_or_sql(self):
        unwrap = cf_function(src(SVC), "unwrapCauseChain")
        self.assertEqual(unwrap.count("scrubSecrets("), 3)  # message x2 (struct / getMessage), detail
        for forbidden in ("form.", "redactFormScope", ".sql", "cgi.", "session."):
            self.assertNotIn(forbidden, unwrap)
        build = cf_function(src(SVC), "buildDiagnostics")
        self.assertIn("diag.rootCauseMessage = scrubSecrets(diag.errorMessage);", build)
        self.assertIn("diag.rootCauseDetail  = scrubSecrets(diag.errorDetail);", build)

    def test_scrub_never_throws(self):
        body = cf_function(src(SVC), "scrubSecrets")
        self.assertIn('return "[unavailable - redaction failed]";', body)


class ScrubBehaviour(unittest.TestCase):
    def test_secrets_removed(self):
        cases = {
            "login failed password=Hunter2! for user": "Hunter2!",
            'bad json {"csrfToken":"ABC123DEF456"}': "ABC123DEF456",
            "CSRFTOKEN = 9f8e7d6c5b4a": "9f8e7d6c5b4a",
            "api_key: sk_live_0000": "sk_live_0000",
            "new_password='pw-secret-1'": "pw-secret-1",
            "Authorization: Bearer eyJhbGciOi.payload.sig": "eyJhbGciOi.payload.sig",
            "url ?access_token=tok_abcdef&x=1": "tok_abcdef",
        }
        for text, secret in cases.items():
            with self.subTest(text=text):
                out = scrub(text)
                self.assertNotIn(secret, out)
                self.assertIn("[REDACTED]", out)

    def test_diagnostic_text_preserved(self):
        for text in (
            "Attribute validation error for tag cfquery.",
            "The value of the attribute datasource, which is currently '', is invalid.",
            "Unknown column 'smoketest_inner_missing_col' in 'field list'",
            "Invalid token '<' found on line 5 at column 2.",
        ):
            with self.subTest(text=text):
                self.assertEqual(scrub(text), text)


class ExplicitDatasource(unittest.TestCase):
    def test_three_statements_carry_the_request_datasource(self):
        for path, fn, marker in CONTAINED:
            with self.subTest(function=fn):
                body = cf_function(src(path), fn)
                tags = re.findall(r"<cfquery(\s[^>]*)>", body, flags=re.I)
                self.assertEqual(len(tags), 1)
                self.assertIn(DS_ATTR, tags[0])
                self.assertIn(marker, body)

    def test_fallback_exists_because_include_requests_skip_request_dsn(self):
        # include/Application.cfc overrides onRequestStart without calling the parent, so
        # request.dsn is not set for direct /include/*.cfm requests; application.dsn always is.
        inc = src("include/Application.cfc")
        self.assertNotIn("request.dsn", inc)
        self.assertNotIn("super.onRequestStart", inc)
        self.assertIn("request.dsn = application.dsn", src("app/Application.cfc"))
        self.assertIn("application.dsn                = _dsn;", src("app/Application.cfc"))


# Release 2.1.1.0.0: the two ownership checks added by #2825/#2817 and #2827 run on every
# social-link edit and every contact page view, so they get the same explicit datasource.
# Proof revision: 9ae8eb03 is the last commit before this change (pinned, not HEAD).
OWNER_CHECKS = [
    ("services/ContactService.cfc", "getContactOwnerId", "FROM contactdetails"),
    ("services/ContactItemService.cfc", "getOwnedItemContactId", "FROM contactitems i"),
]
OWNER_CHECKS_PRE_FIX_REV = "9ae8eb03"


class OwnershipChecksExplicitDatasource(unittest.TestCase):
    def tags(self, text, fn):
        body = cf_function(text, fn)
        return body, re.findall(r"<cfquery(\s[^>]*)>", body, flags=re.I)

    def test_both_owner_checks_carry_the_request_datasource(self):
        for path, fn, marker in OWNER_CHECKS:
            with self.subTest(function=fn):
                body, tags = self.tags(src(path), fn)
                self.assertEqual(len(tags), 1)
                self.assertIn(DS_ATTR, tags[0])
                self.assertIn(marker, body)

    def test_check_fails_on_the_pre_fix_revision(self):
        for path, fn, _ in OWNER_CHECKS:
            with self.subTest(function=fn):
                _, tags = self.tags(rev_src(OWNER_CHECKS_PRE_FIX_REV, path), fn)
                self.assertEqual(len(tags), 1)
                self.assertNotIn("datasource", tags[0])


class MyTeamPanelExplicitDatasource(unittest.TestCase):
    """#2833: prod ERR-F7EE56EB (error_tickets 626, 2026-12-11) failed in SELcontactdetails_24683, the dashboard
    My Team panel (include/qry/myteam_499_1.cfm), with the no-datasource <cfquery> pattern."""
    PATH = "services/ContactService.cfc"
    FN = "SELcontactdetails_24683"
    PRE_FIX_REV = "7d79f88a"

    def tag(self, text):
        tags = re.findall(r"<cfquery(\s[^>]*)>", cf_function(text, self.FN), flags=re.I)
        self.assertEqual(len(tags), 1)
        return tags[0]

    def test_carries_the_request_datasource(self):
        self.assertIn(DS_ATTR, self.tag(src(self.PATH)))

    def test_check_fails_on_the_pre_fix_revision(self):
        self.assertNotIn("datasource", self.tag(rev_src(self.PRE_FIX_REV, self.PATH)))

    def test_caller_is_the_dashboard_my_team_panel(self):
        self.assertIn("contactService.SELcontactdetails_24683(userId=userid)", src("include/qry/myteam_499_1.cfm"))


if __name__ == "__main__":
    unittest.main()

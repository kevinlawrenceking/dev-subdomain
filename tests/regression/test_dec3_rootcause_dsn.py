"""2026-12-03 (ERR-5CCAEA7A): root-cause capture repair + explicit datasource on three queries."""
import re
import unittest

from _tao import cf_function, src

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


if __name__ == "__main__":
    unittest.main()

"""Ticket 2832: a five-digit year ("20266-12-08") passed isDate() on Add Audition and reached
MySQL, which rejected it for audprojects.audprojectdate and the user saw an application
exception.

The fix adds DateValidationService.checkIsoDate (strict yyyy-MM-dd, real calendar date, year
1900-2099), calls it in every audition/appointment add and update handler before the first
write, shows a field-level message page instead of an exception, and adds a matching Parsley
pattern to the date inputs. These tests mirror the CFC rules in Python, pin the mirror to the
CFC source, and check the handler wiring and the client-side pattern.
"""
import calendar
import json
import re
import shutil
import subprocess
import unittest

from _tao import src, strip_cf_comments, cf_function

MIN_YEAR, MAX_YEAR = 1900, 2099
MSG_REQUIRED = "This date is required."
MSG_FORMAT = "Enter the date as YYYY-MM-DD with a four-digit year."
MSG_YEAR = "The year must be between 1900 and 2099."
MSG_CALENDAR = "That date does not exist on the calendar."

PARSLEY_PATTERN = "^(19|20)[0-9]{2}-(0[1-9]|1[0-2])-(0[1-9]|[12][0-9]|3[01])$"


def check_iso_date(value, allow_blank=True):
    """Python mirror of DateValidationService.checkIsoDate."""
    s = (value or "").strip()
    if not s:
        return {"valid": allow_blank, "blank": True, "value": "",
                "message": "" if allow_blank else MSG_REQUIRED}
    if not re.fullmatch(r"[0-9]{4}-[0-9]{2}-[0-9]{2}", s):
        return {"valid": False, "blank": False, "value": "", "message": MSG_FORMAT}
    y, m, d = (int(p) for p in s.split("-"))
    if y < MIN_YEAR or y > MAX_YEAR:
        return {"valid": False, "blank": False, "value": "", "message": MSG_YEAR}
    if m < 1 or m > 12 or d < 1 or d > calendar.monthrange(y, m)[1]:
        return {"valid": False, "blank": False, "value": "", "message": MSG_CALENDAR}
    return {"valid": True, "blank": False, "value": s, "message": ""}


class StrictDateRules(unittest.TestCase):
    def test_production_value_is_rejected(self):
        r = check_iso_date("20266-12-08")
        self.assertFalse(r["valid"])
        self.assertEqual(r["message"], MSG_FORMAT)

    def test_real_dates_pass(self):
        for v in ("2026-12-08", "2024-02-29", "1900-01-01", "2099-12-31", " 2026-01-31 "):
            r = check_iso_date(v)
            self.assertTrue(r["valid"], v)
            self.assertEqual(r["value"], v.strip())

    def test_impossible_calendar_dates_fail(self):
        for v in ("2026-02-30", "2025-02-29", "2026-04-31", "2026-13-01", "2026-00-10", "2026-01-00"):
            self.assertEqual(check_iso_date(v)["message"], MSG_CALENDAR, v)

    def test_wrong_shapes_fail(self):
        for v in ("2026-2-3", "12/08/2026", "2026/12/08", "202-12-08", "2026-12-08T10:00",
                  "2026-12-08x", "abcd-ef-gh", "+2026-12-08", "2026-12-8"):
            self.assertEqual(check_iso_date(v)["message"], MSG_FORMAT, v)

    def test_year_range(self):
        self.assertEqual(check_iso_date("1899-12-31")["message"], MSG_YEAR)
        self.assertEqual(check_iso_date("2100-01-01")["message"], MSG_YEAR)
        self.assertEqual(check_iso_date("0000-01-01")["message"], MSG_YEAR)

    def test_blank_follows_the_caller(self):
        self.assertTrue(check_iso_date("", True)["valid"])
        self.assertTrue(check_iso_date("   ", True)["blank"])
        r = check_iso_date("", False)
        self.assertFalse(r["valid"])
        self.assertEqual(r["message"], MSG_REQUIRED)


class MirrorMatchesTheCfc(unittest.TestCase):
    def setUp(self):
        self.cfc = src("services/DateValidationService.cfc")

    def test_rules_and_messages(self):
        self.assertIn("variables.MIN_YEAR = %d;" % MIN_YEAR, self.cfc)
        self.assertIn("variables.MAX_YEAR = %d;" % MAX_YEAR, self.cfc)
        self.assertIn('reFind("^[0-9]{4}-[0-9]{2}-[0-9]{2}$", s)', self.cfc)
        self.assertIn("daysInMonth(createDate(y, m, 1))", self.cfc)
        for msg in (MSG_REQUIRED, MSG_FORMAT, MSG_CALENDAR):
            self.assertIn('"%s"' % msg, self.cfc)
        self.assertIn('"The year must be between " & variables.MIN_YEAR & " and " & variables.MAX_YEAR & "."',
                      self.cfc)

    def test_does_not_rely_on_isdate(self):
        code = re.sub(r"/\*.*?\*/", "", self.cfc, flags=re.S)
        self.assertNotIn("isDate(", code)
        self.assertNotIn("parseDateTime(", code)


def first_index(text, needles):
    hits = [text.index(n) for n in needles if n in text]
    return min(hits) if hits else -1


class HandlersValidateBeforeWriting(unittest.TestCase):
    # handler, allowBlank, the first write the check must precede
    CASES = [
        ("include/audition-add2.cfm", "true", ["<cftransaction>"]),
        ("include/remoteaudaddform2.cfm", "true", ["audlocations_ins_218_1.cfm", "auditions_ins.cfm"]),
        ("include/remoteaudupdateform2.cfm", "false", ["insert_28_11.cfm", "auditions_upd.cfm"]),
        ("include/appoint-add2.cfm", "false", ["audprojects_ins.cfm", "<cfquery"]),
        ("include/appoint-update2.cfm", "true", ["update_18_1.cfm", "d_18_2.cfm"]),
    ]

    def test_each_handler_checks_strictly_before_the_first_write(self):
        for path, allow_blank, writes in self.CASES:
            with self.subTest(path=path):
                code = strip_cf_comments(src(path))
                check = code.find('request.svc("DateValidationService").checkIsoDate(')
                self.assertNotEqual(check, -1, "no strict date check")
                self.assertIn("allowBlank = %s)" % allow_blank, code[check:check + 200])
                write = first_index(code, writes)
                self.assertNotEqual(write, -1)
                self.assertLess(check, write, "date check must run before the first write")
                error = code.find('<cfinclude template="/include/form_field_error.cfm" />')
                self.assertTrue(check < error < write, "field error page must stop the request before writing")

    def test_add_audition_no_longer_trusts_isdate(self):
        code = strip_cf_comments(src("include/audition-add2.cfm"))
        self.assertNotIn("isDate(new_eventStart)", code)
        self.assertIn("<cfset new_eventStart = dateCheck.value />", code)

    def test_error_page_is_a_message_not_an_exception(self):
        page = src("include/form_field_error.cfm")
        self.assertIn("Nothing was saved. Please correct the following:", page)
        self.assertIn("encodeForHTML(fe.message)", page)
        self.assertIn("encodeForHTML(left(fe.value, 50))", page)
        self.assertIn("<cfabort />", page)
        self.assertNotIn("<cfthrow", page)


class ServiceGuard(unittest.TestCase):
    def setUp(self):
        self.fn = cf_function(src("services/AuditionProjectService.cfc"), "INSaudprojects_24585")

    def test_strict_check_before_insert(self):
        check = self.fn.index('request.svc("DateValidationService").checkIsoDate(input = arguments.new_eventStart, allowBlank = true)')
        self.assertLess(check, self.fn.index("INSERT INTO audprojects"))
        self.assertIn('<cfthrow type="validation"', self.fn)

    def test_blank_keeps_the_2557_creation_date_fallback(self):
        self.assertIn("<cfif NOT local.dateCheck.blank>", self.fn)
        self.assertIn("NOW(),", self.fn)
        self.assertIn("CURDATE()", self.fn)
        self.assertNotIn("isDate(arguments.new_eventStart)", self.fn)


class ClientSidePattern(unittest.TestCase):
    INPUTS = [
        ("include/audition-add.cfm", 'name="new_eventStart"'),
        ("include/remoteaudaddform.cfm", 'name="new_eventStart"'),
        ("include/remoteaudupdateform.cfm", 'name="new_eventStart"'),
        ("include/appoint-add.cfm", 'name="eventStart"'),
        ("include/appoint-update.cfm", 'name="eventStart"'),
    ]
    OPTIONAL = {"include/appoint-update.cfm"}

    def input_tag(self, path, name):
        tags = re.findall(r"<input\b[^>]*" + re.escape(name) + r"[^>]*>", src(path), flags=re.S)
        self.assertEqual(len(tags), 1, path)
        return tags[0]

    def test_every_date_input_has_the_pattern_and_its_own_messages(self):
        for path, name in self.INPUTS:
            with self.subTest(path=path):
                tag = self.input_tag(path, name)
                self.assertIn('data-parsley-pattern="%s"' % PARSLEY_PATTERN, tag)
                self.assertIn("data-parsley-pattern-message=", tag)
                # data-parsley-error-message overrides every constraint message, so it would
                # hide the pattern message behind "Start Date is required".
                self.assertNotIn("data-parsley-error-message", tag)
                if path not in self.OPTIONAL:
                    self.assertIn('data-parsley-required-message="Start Date is required"', tag)

    def test_pattern_agrees_with_the_server_on_shape_and_range(self):
        rx = re.compile(PARSLEY_PATTERN)
        for v in ("20266-12-08", "2026-2-3", "1899-12-31", "2100-01-01", "2026-13-01", "2026-12-32"):
            self.assertIsNone(rx.match(v), v)
            self.assertFalse(check_iso_date(v)["valid"], v)
        for v in ("2026-12-08", "1900-01-01", "2099-12-31", "2024-02-29"):
            self.assertIsNotNone(rx.match(v), v)
            self.assertTrue(check_iso_date(v)["valid"], v)
        # The pattern cannot know month lengths; the server catches these.
        self.assertIsNotNone(rx.match("2026-02-30"))
        self.assertFalse(check_iso_date("2026-02-30")["valid"])


class SetupWizardAuditions(unittest.TestCase):
    def test_server_checks_every_date_before_the_transaction(self):
        code = strip_cf_comments(src("ajax/setup-wizard/save-step4.cfm"))
        check = code.index("dateService.checkIsoDate(input = (auditions[audIdx].audDate")
        self.assertIn("allowBlank = true)", code[check:check + 120])
        self.assertLess(check, code.index("<cftransaction>"))
        self.assertLess(code.index('"success": false', check), code.index("<cftransaction>"))
        self.assertNotIn("isDate(audDate)", code)

    def wizard_js(self):
        page = src("app/setup-wizard/steps/step4.cfm")
        start = page.index("window.wizardIsRealIsoDate = function")
        return page[start:page.index("\n};", start) + 3]

    def test_client_blocks_next_on_a_bad_date(self):
        page = src("app/setup-wizard/steps/step4.cfm")
        self.assertIn("if (!wizardIsRealIsoDate($date.val())) { $date.addClass('is-invalid'); badDate = true; }", page)
        self.assertIn("if (badDate) {", page)

    @unittest.skipUnless(shutil.which("node"), "node not installed")
    def test_client_check_agrees_with_the_server(self):
        cases = ["", "  ", "2026-12-08", "2024-02-29", "1900-01-01", "2099-12-31", "20266-12-08",
                 "2026-02-30", "2025-02-29", "2026-2-3", "1899-12-31", "2100-01-01", "2026-13-01",
                 "2026-04-31", "12/08/2026"]
        script = "var window = {};\n" + self.wizard_js() + \
            "\nprocess.stdout.write(JSON.stringify(%s.map(window.wizardIsRealIsoDate)));" % json.dumps(cases)
        out = subprocess.run(["node", "-e", script], capture_output=True, text=True, timeout=30)
        self.assertEqual(out.returncode, 0, out.stderr)
        got = json.loads(out.stdout)
        for value, ok in zip(cases, got):
            self.assertEqual(ok, check_iso_date(value, True)["valid"], repr(value))


if __name__ == "__main__":
    unittest.main()

"""Tickets 2828 / 2829 / 2830 / 2831: contact export to Excel.

cfspreadsheet action="write" fails on the shared CF server inside Apache POI
(NoSuchMethodError ZipArchiveOutputStream.putArchiveEntry). The export now writes the workbook
with services/XlsxWriterService.cfc (java.util.zip, no POI).

CFML cannot run here, so the workbook checks use a Python twin of the writer whose fixed
package parts are read from the CFC source itself, and whose cell rules are pinned to the CFC
by source assertions. The twin's output is then read back with openpyxl and, when Microsoft
Excel is installed, opened in Excel.
"""
import datetime
import os
import re
import shutil
import subprocess
import tempfile
import unittest
import zipfile

from _tao import (src, strip_cf_comments, cf_function, cfqueries, unparameterized_hashes,
                  cfsql_to_driver, skip_without_db, dev_ro)

CFC = "services/XlsxWriterService.cfc"
EXPORT = "include/exportContacts.cfm"

COLUMNS = ["ID", "FirstName", "lastname", "Tag1", "Tag2", "Tag3", "BusinessEmail", "PersonalEmail",
           "WorkPhone", "MobilePhone", "HomePhone", "Company", "Address", "Address2", "City",
           "State", "Zip", "Country", "ContactMeetingDate", "ContactMeetingLoc", "ContactBirthday",
           "Website"]
KINDS = {"ID": "number", "ContactMeetingDate": "date", "ContactBirthday": "date"}

TAB, LF, CR = chr(9), chr(10), chr(13)
FORMULAS = ['=HYPERLINK("http://x.test","click")', "+1 555 0100", "-2+3", "@SUM(A1:A2)",
            "=1+1", TAB + "=cmd"]


def cfc_static_parts():
    text = src(CFC)
    body = text[text.index("public array function staticParts()"):text.index("public string function workbookXml")]
    parts = re.findall(r'\{ name: "([^"]+)", xml: \'([^\']*)\' \}', body)
    assert len(parts) == 4, parts
    return parts


def cfc_workbook_template():
    m = re.search(r"return '(<\?xml[^']*<sheet name=\")' & xmlText\(arguments\.sheetName\) & '([^']*)';",
                  src(CFC))
    assert m, "workbookXml literal not found"
    return m.group(1), m.group(2)


# ---- Python twin of XlsxWriterService (rules pinned by SourcePinsTheTwin) ----
ILLEGAL = re.compile("[" + chr(0) + "-" + chr(8) + chr(11) + chr(12) + chr(14) + "-" + chr(31)
                     + chr(0xFFFE) + chr(0xFFFF) + "]")


def xml_text(s):
    s = ILLEGAL.sub("", s)[:32767]
    return s.replace("&", "&amp;").replace("<", "&lt;").replace(">", "&gt;").replace('"', "&quot;")


def col_letter(n):
    out = ""
    while n > 0:
        m = (n - 1) % 26
        out = chr(65 + m) + out
        n = (n - 1 - m) // 26
    return out


def string_cell(ref, text, style=0):
    s = ' s="%d"' % style if style else ""
    return '<c r="%s" t="inlineStr"%s><is><t xml:space="preserve">%s</t></is></c>' % (ref, s, xml_text(text))


def cell(ref, value, kind):
    if value is None or value == "":
        return ""
    if kind == "number" and re.match(r"^\s*-?\d+(\.\d+)?\s*$", str(value)):
        return '<c r="%s"><v>%s</v></c>' % (ref, str(value).strip())
    if kind == "date" and isinstance(value, datetime.date):
        return '<c r="%s" s="2"><v>%d</v></c>' % (ref, (value - datetime.date(1899, 12, 30)).days)
    return string_cell(ref, str(value))


def cols_xml(rows):
    out = "<cols>"
    for i, c in enumerate(COLUMNS, 1):
        widest = len(c)
        if KINDS.get(c) == "date":
            widest = max(widest, 10)
        else:
            for row in rows:
                v = row.get(c)
                if v is not None:
                    widest = max(widest, len(str(v).split(LF)[0]))
        out += '<col min="%d" max="%d" width="%d" customWidth="1"/>' % (i, i, min(max(widest + 2, 10), 60))
    return out + "</cols>"


def sheet_xml(rows):
    out = ['<?xml version="1.0" encoding="UTF-8" standalone="yes"?><worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">',
           cols_xml(rows), "<sheetData>", '<row r="1">']
    out += [string_cell(col_letter(i) + "1", c, 1) for i, c in enumerate(COLUMNS, 1)]
    out.append("</row>")
    for r, row in enumerate(rows, 2):
        out.append('<row r="%d">' % r)
        out += [cell(col_letter(i) + str(r), row.get(c, ""), KINDS.get(c, "string")) for i, c in enumerate(COLUMNS, 1)]
        out.append("</row>")
    out.append("</sheetData></worksheet>")
    return "".join(out)


def build_workbook(rows, path, sheet_name="Contacts Export"):
    head, tail = cfc_workbook_template()
    parts = cfc_static_parts() + [("xl/workbook.xml", head + xml_text(sheet_name) + tail),
                                  ("xl/worksheets/sheet1.xml", sheet_xml(rows))]
    with zipfile.ZipFile(path, "w", zipfile.ZIP_DEFLATED) as z:
        for name, xml in parts:
            z.writestr(name, xml.encode("utf-8"))


SUPPLEMENTARY = chr(0x20BB7)  # CJK ideograph outside the BMP (a surrogate pair in Java/CF strings)
TOKYO = chr(0x6771) + chr(0x4EAC)
FIXTURE = [
    {"ID": 157718, "FirstName": "Zo" + chr(0xEB), "lastname": chr(0xD1) + "u" + chr(0xF1) + "ez-O'Brien",
     "Tag1": "Casting & Co", "Company": '<b>Acme</b> "Films"', "City": TOKYO + " " + SUPPLEMENTARY,
     "Zip": "02134", "WorkPhone": "+1 555 0100", "Address": "Line one" + LF + "Line two" + TAB + "Tabbed",
     "ContactMeetingDate": datetime.date(2026, 12, 8), "ContactBirthday": None,
     "Website": "https://example.test/?a=1&b=2", "Tag2": "", "Tag3": None},
    {"ID": 157726, "FirstName": "Bad" + chr(1) + "Control" + chr(11) + "Chars", "lastname": "x" * 40000,
     "Tag1": FORMULAS[0], "Tag2": FORMULAS[1], "Tag3": FORMULAS[2], "BusinessEmail": FORMULAS[3],
     "PersonalEmail": FORMULAS[4], "HomePhone": FORMULAS[5]},
]


def openpyxl_or_skip():
    try:
        import openpyxl
        return openpyxl
    except ImportError:
        raise unittest.SkipTest("openpyxl not installed")


class WorkbookContent(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        openpyxl = openpyxl_or_skip()
        cls.tmp = tempfile.mkdtemp(prefix="t2828_")
        cls.path = os.path.join(cls.tmp, "contacts_export.xlsx")
        build_workbook(FIXTURE, cls.path)
        cls.wb = openpyxl.load_workbook(cls.path)
        cls.ws = cls.wb["Contacts Export"]
        with zipfile.ZipFile(cls.path) as z:
            cls.sheet = z.read("xl/worksheets/sheet1.xml").decode("utf-8")

    @classmethod
    def tearDownClass(cls):
        shutil.rmtree(cls.tmp, ignore_errors=True)

    def value(self, row, col):
        return self.ws.cell(row=row, column=COLUMNS.index(col) + 1)

    def test_header_row_keeps_the_export_columns_in_order_and_bold(self):
        self.assertEqual([c.value for c in self.ws[1]], COLUMNS)
        self.assertTrue(all(c.font.b for c in self.ws[1]))

    def test_unicode_and_special_characters_round_trip(self):
        row = FIXTURE[0]
        for col in ("FirstName", "lastname", "Tag1", "Company", "City", "Address", "Website", "WorkPhone"):
            self.assertEqual(self.value(2, col).value, row[col], col)

    def test_text_that_looks_numeric_stays_text(self):
        self.assertEqual(self.value(2, "Zip").value, "02134")
        self.assertEqual(self.value(2, "Zip").data_type, "s")

    def test_types(self):
        self.assertEqual(self.value(2, "ID").value, 157718)
        self.assertEqual(self.value(2, "ContactMeetingDate").value, datetime.datetime(2026, 12, 8))
        self.assertEqual(self.value(2, "ContactMeetingDate").number_format, "yyyy\\-mm\\-dd")

    def test_date_columns_are_wide_enough(self):
        width = self.ws.column_dimensions[col_letter(COLUMNS.index("ContactMeetingDate") + 1)].width
        self.assertGreaterEqual(width, 12)

    def test_empty_values_stay_empty(self):
        for col in ("Tag2", "Tag3", "ContactBirthday", "Country"):
            self.assertIsNone(self.value(2, col).value, col)

    def test_illegal_xml_characters_are_dropped_and_long_text_is_capped(self):
        self.assertEqual(self.value(3, "FirstName").value, "BadControlChars")
        self.assertEqual(len(self.value(3, "lastname").value), 32767)

    def test_formula_injection_values_are_inert_text(self):
        self.assertNotIn("<f>", self.sheet)
        self.assertNotIn("<f ", self.sheet)
        for col, expected in zip(("Tag1", "Tag2", "Tag3", "BusinessEmail", "PersonalEmail", "HomePhone"), FORMULAS):
            c = self.value(3, col)
            self.assertEqual(c.value, expected)
            self.assertEqual(c.data_type, "s", col)


def excel_available():
    if os.name != "nt" or not shutil.which("powershell"):
        return False
    for root in (os.environ.get("ProgramFiles", ""), os.environ.get("ProgramFiles(x86)", "")):
        if root and os.path.exists(os.path.join(root, "Microsoft Office", "root", "Office16", "EXCEL.EXE")):
            return True
    return False


@unittest.skipUnless(excel_available(), "Microsoft Excel not installed")
class OpensInExcel(unittest.TestCase):
    def test_excel_opens_the_file_and_reads_the_cells(self):
        tmp = tempfile.mkdtemp(prefix="t2828x_")
        try:
            path = os.path.join(tmp, "contacts_export.xlsx")
            build_workbook(FIXTURE, path)
            ps = (
                "$ErrorActionPreference='Stop';"
                "$x=New-Object -ComObject Excel.Application;$x.DisplayAlerts=$false;"
                "try{$wb=$x.Workbooks.Open($env:T2828_PATH,0,$true);$ws=$wb.Worksheets.Item(1);"
                "$o=@($ws.Name,$ws.Cells.Item(1,1).Text,$ws.Cells.Item(2,2).Text,$ws.Cells.Item(2,19).Text,"
                "$ws.Cells.Item(3,4).Formula,$ws.Cells.Item(3,4).HasFormula,$ws.UsedRange.Rows.Count,"
                "$ws.Cells.Item(2,15).Text);"
                "$wb.Close($false);[Console]::OutputEncoding=[Text.Encoding]::UTF8;$o -join '|'}"
                "finally{$x.Quit();[void][Runtime.InteropServices.Marshal]::ReleaseComObject($x)}"
            )
            env = dict(os.environ, T2828_PATH=path)
            out = subprocess.run(["powershell", "-NoProfile", "-NonInteractive", "-Command", ps],
                                 capture_output=True, timeout=180, env=env)
            self.assertEqual(out.returncode, 0, out.stderr.decode("utf-8", "replace"))
            fields = out.stdout.decode("utf-8", "replace").strip().split("|")
            self.assertEqual(fields[0], "Contacts Export")
            self.assertEqual(fields[1], "ID")
            self.assertEqual(fields[2], FIXTURE[0]["FirstName"])
            self.assertEqual(fields[3], "2026-12-08")
            self.assertEqual(fields[5], "False", "a formula-looking value must not become a formula")
            self.assertEqual(fields[6], "3")
            self.assertEqual(fields[7], FIXTURE[0]["City"])
        finally:
            shutil.rmtree(tmp, ignore_errors=True)


class SourcePinsTheTwin(unittest.TestCase):
    def setUp(self):
        self.cfc = src(CFC).replace("\r\n", "\n")

    def test_writer_uses_the_jdk_zip_not_poi(self):
        code = re.sub(r"/\*.*?\*/", "", self.cfc, flags=re.S)
        self.assertIn('createObject("java", "java.util.zip.ZipOutputStream")', code)
        self.assertNotRegex(code, r"(?i)\bpoi\b|cfspreadsheet|spreadsheetNew|spreadsheetWrite|commons\.compress")
        # ASCII-only source: the regex escapes below must stay escapes, not raw characters.
        self.assertTrue(all(ord(ch) < 128 for ch in self.cfc))

    def test_cell_rules_match_the_twin(self):
        c = self.cfc
        bs = chr(92)
        self.assertIn('t="inlineStr"', c)
        self.assertIn('<is><t xml:space="preserve">', c)
        illegal = "[{0}x00-{0}x08{0}x0B{0}x0C{0}x0E-{0}x1F{0}uFFFE{0}uFFFF]".format(bs)
        self.assertIn('replaceAll("%s", "")' % illegal, c)
        self.assertIn("variables.CELL_MAX = 32767;", c)
        self.assertIn("variables.STYLE_HEADER = 1;", c)
        self.assertIn("variables.STYLE_DATE = 2;", c)
        self.assertIn("createDate(1899, 12, 30)", c)
        self.assertIn('if (isSimpleValue(v) AND NOT len(v)) {\n            return "";', c)
        self.assertIn("min(max(widest + 2, 10), 60)", c)
        self.assertIn("widest = max(widest, len(listFirst(v, chr(10))));", c)
        for esc in ('"&", "&amp;"', '"<", "&lt;"', '">", "&gt;"', "'\"', \"&quot;\""):
            self.assertIn(esc, c)
        self.assertNotIn("<f>", c)
        self.assertNotIn("<f ", c)

    def test_export_page_uses_the_writer(self):
        page = strip_cf_comments(src(EXPORT))
        self.assertNotIn("<cfspreadsheet", page)
        self.assertIn('request.svc("XlsxWriterService").writeQuery(', page)
        self.assertIn('sheetName = "Contacts Export"', page)
        self.assertIn("/include/qry/export_ac_115_15.cfm", page)
        self.assertIn('type="application/vnd.openxmlformats-officedocument.spreadsheetml.sheet"', page)

    def test_export_columns_are_unchanged(self):
        body = cf_function(src("services/ExportItemService.cfc"), "SELexportitems")
        sql = re.sub(r"\s+", " ", body)
        cols = re.search(r"SELECT (.*?) FROM exportitems", sql).group(1)
        names = [re.split(r"\s+AS\s+", col.strip(), flags=re.I)[-1] for col in cols.split(",")]
        self.assertEqual(names, COLUMNS)


class CrossUserIsolation(unittest.TestCase):
    def test_export_is_pinned_to_the_session_user(self):
        page = strip_cf_comments(src(EXPORT))
        pin = page.index("<cfset userid = val(session.userid) />")
        self.assertLess(pin, page.index("/include/qry/AddExport_115_1.cfm"))
        self.assertLess(pin, page.index("/include/qry/x_115_2.cfm"))
        self.assertIn('reFind("^[0-9]{1,10}$", trim(rawContactId))', page)

    def test_contact_query_filters_by_owner(self):
        body = cf_function(src("services/ContactService.cfc"), "SELcontactdetails_23888")
        (attrs, sql), = list(cfqueries(body))
        self.assertEqual(unparameterized_hashes(sql), [])
        self.assertRegex(sql, r'd\.userid = <cfqueryparam cfsqltype="cf_sql_integer" value="#arguments\.userId#">')
        self.assertRegex(sql, r'd\.contactid IN \(<cfqueryparam[^>]*list="true"')

    def test_export_rows_come_from_this_export_only(self):
        body = cf_function(src("services/ExportItemService.cfc"), "SELexportitems")
        self.assertRegex(body, r"WHERE exportid = <cfqueryparam")

    @skip_without_db
    def test_another_users_contact_ids_return_nothing(self):
        body = cf_function(src("services/ContactService.cfc"), "SELcontactdetails_23888")
        (attrs, sql), = list(cfqueries(body))
        # Literal-valued params (value="Active") have no variable to bind; inline them as SQL text.
        sql = re.sub(r'<cfqueryparam[^>]*value="([A-Za-z0-9 _-]*)"[^>]*>',
                     lambda m: "'" + m.group(1) + "'", sql)
        sql = cfsql_to_driver(sql)
        with dev_ro() as cur:
            cur.execute("SELECT d.contactid AS contactid, d.userid AS userid FROM contactdetails d "
                        "WHERE d.contactStatus = 'Active' ORDER BY d.contactid DESC LIMIT 1")
            row = cur.fetchone()
            if not row:
                self.skipTest("no active contacts on dev")
            cur.execute("SELECT MAX(userid) AS other FROM contactdetails WHERE userid <> %(u)s", {"u": row["userid"]})
            other = cur.fetchone()["other"]
            ids = (row["contactid"],)
            cur.execute(sql, {"userId": row["userid"], "idList": ids})
            self.assertEqual(len(cur.fetchall()), 1)
            cur.execute(sql, {"userId": other, "idList": ids})
            self.assertEqual(len(cur.fetchall()), 0, "another user's contact id must not export")


if __name__ == "__main__":
    unittest.main()

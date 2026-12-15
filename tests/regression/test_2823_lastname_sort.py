"""Ticket 2823: relationships can be listed alphabetically by last name.

The lists only sorted by col1 (contactFullName, the full name as typed). The fix adds a
"First name / Last name" choice that applies to the table (server-side DataTables in
contacts_ss.cfm) and the gallery (qry/contacts_gallery.cfm). The last name is derived in SQL,
with no schema change: parenthetical notes such as the "(I)"/"(II)" disambiguators (about
7,600 production names) are dropped, punctuation becomes spaces except apostrophes and hyphens
inside a word, whitespace is collapsed, trailing suffixes (Jr, Sr, II, III, IV, CSA, Esq, PhD,
MD, Inc, LLC) are stripped, and the last remaining word is the key. The full name and then
contactid are secondary keys, so pages never overlap.
"""
import re
import unittest

from _tao import src, strip_cf_comments, skip_without_db, dev_ro

SUFFIXES = ("jr", "sr", "ii", "iii", "iv", "csa", "esq", "phd", "md", "inc", "llc")
APOS = "''\\\\x{2019}"  # SQL text of the apostrophe class members: ' (doubled) and U+2019

EXPECTED_SQL = (
    "SUBSTRING_INDEX(REGEXP_REPLACE(TRIM(REGEXP_REPLACE(REGEXP_REPLACE(REGEXP_REPLACE("
    "COALESCE(col1, ''), '\\\\([^)]*\\\\)', ' '), "
    "'[^[:alnum:][:space:]" + APOS + "-]|(?<![[:alnum:]])[" + APOS + "-]|[" + APOS + "-](?![[:alnum:]])', ' '), "
    "'[[:space:]]+', ' ')), '( (" + "|".join(SUFFIXES) + "))+$', '', 1, 0, 'i'), ' ', -1)"
)


def last_name_key(name):
    """Python mirror of lastNameSortSql (include/qry/contact_lastname_sort.cfm)."""
    s = re.sub(r"\([^)]*\)", " ", name or "")
    s = re.sub(r"[^\w\s'’-]|_|(?<![^\W_])['’-]|['’-](?![^\W_])", " ", s)
    s = re.sub(r"\s+", " ", s).strip()
    s = re.sub(r"( (" + "|".join(SUFFIXES) + r"))+$", "", s, flags=re.I)
    return s.split(" ")[-1]


CASES = [
    ("Mary Jo Smith", "Smith"),
    ("John Smith Jr.", "Smith"),
    ("Robert Downey, Jr.", "Downey"),
    ("Henry Ford III", "Ford"),
    ("Joe Biden Sr IV", "Biden"),
    ("Madonna", "Madonna"),
    ("Jr", "Jr"),
    ("  Ann   Lee  ", "Lee"),
    ("Ann\tLee", "Lee"),
    ("Pat O'Brien", "O'Brien"),
    ("Pat O’Brien", "O’Brien"),
    ("Jane Smith-Jones", "Smith-Jones"),
    ("John Smith (I)", "Smith"),
    ("John Smith (II)", "Smith"),
    ("Henry Ford III (II)", "Ford"),
    ("Jane (JJ) Doe", "Doe"),
    ("Kenji Watanabe (Casting)", "Watanabe"),
    ("Jane Doe, CSA", "Doe"),
    ("Dr. Jane Doe, PhD", "Doe"),
    ("Acme Casting, Inc.", "Casting"),
    ("Tom Hanks -", "Hanks"),
    ("Sam Li", "Li"),
    ("Ian Iv", "Ian"),
    ("Chloé Zhao", "Zhao"),
    ("Zoë Kravitz", "Kravitz"),
    ("(Casting Office)", ""),
    ("", ""),
]


class LastNameRules(unittest.TestCase):
    def test_cases(self):
        for name, key in CASES:
            self.assertEqual(last_name_key(name), key, repr(name))

    def test_order_is_by_last_name_then_full_name(self):
        names = ["Mary Jo Smith", "Adam Smith", "Zed Adams", "Madonna", "Bob Smith Jr."]
        ordered = sorted(names, key=lambda n: (last_name_key(n).casefold(), n.casefold()))
        self.assertEqual(ordered, ["Zed Adams", "Madonna", "Adam Smith", "Bob Smith Jr.", "Mary Jo Smith"])


class SortSqlInclude(unittest.TestCase):
    def test_include_holds_the_mirrored_expression(self):
        inc = src("include/qry/contact_lastname_sort.cfm")
        m = re.search(r'<cfset lastNameSortSql = "(.*)" />', inc)
        self.assertIsNotNone(m)
        self.assertEqual(m.group(1), EXPECTED_SQL)

    def test_expression_is_fixed_text(self):
        inc = strip_cf_comments(src("include/qry/contact_lastname_sort.cfm"))
        self.assertNotIn("#", inc, "no CF interpolation in the sort SQL")
        self.assertTrue(inc.isascii())


class TableView(unittest.TestCase):
    def setUp(self):
        self.ss = strip_cf_comments(src("include/contacts_ss.cfm"))

    def test_last_name_order_has_full_name_and_id_tiebreakers(self):
        self.assertIn('nameSortLast = structKeyExists(form, "namesort") AND form.namesort IS "last"', self.ss)
        self.assertIn('lastNameSortSql & " " & orderDir & ", col1 " & orderDir & ", contactid " & orderDir', self.ss)
        self.assertIn('lastNameSortSql & " ASC, col1 ASC, contactid ASC"', self.ss)
        self.assertIn('<cfcase value="1"><cfset orderClause = "ORDER BY " & nameOrder></cfcase>', self.ss)

    def test_full_name_order_is_unchanged(self):
        self.assertIn('<cfset nameOrder = "col1 " & orderDir>', self.ss)
        self.assertIn('<cfset nameOrder = "col1 ASC">', self.ss)
        for col in ("col2b", "col5", "col3", "col4"):
            self.assertIn('orderClause = "ORDER BY %s " & orderDir' % col, self.ss)

    def test_filters_and_pagination_still_apply(self):
        page = self.ss[self.ss.index('<cfquery name="qPage">'):]
        page = page[:page.index("</cfquery>")]
        for needle in ("valuetype = 'tags'", "import_v3_rows", "col1 LIKE", "contacts_ss_followup",
                       "#preserveSingleQuotes(orderClause)#", "LIMIT <cfqueryparam value=\"#val(start)#\""):
            self.assertIn(needle, page)
        self.assertLess(page.index("preserveSingleQuotes(orderClause)"), page.index("LIMIT"))

    def test_table_sends_the_choice(self):
        tbl = src("include/contacts_table.cfm")
        self.assertIn('<cfinclude template="/include/contact_namesort.cfm" />', tbl)
        self.assertIn("d.namesort       = '<cfoutput>#JSStringFormat(namesort)#</cfoutput>';", tbl)


class GalleryView(unittest.TestCase):
    def test_gallery_uses_the_same_key_and_tiebreakers(self):
        q = strip_cf_comments(src("include/qry/contacts_gallery.cfm"))
        self.assertIn('<cfinclude template="/include/contact_namesort.cfm" />', q)
        self.assertIn('<cfinclude template="/include/qry/contact_lastname_sort.cfm" />', q)
        self.assertIn("ORDER BY #preserveSingleQuotes(lastNameSortSql)# ASC, col1 ASC, contactid ASC", q)
        self.assertRegex(q, r'<cfelse>\s*ORDER BY col1\s*</cfif>')
        self.assertIn("gallerysearch", q)
        self.assertIn("valuetype = 'tags'", q)


class Choice(unittest.TestCase):
    def test_resolver_accepts_only_first_or_last(self):
        r = src("include/contact_namesort.cfm")
        self.assertIn('<cfparam name="session.contactNameSort" default="first" />', r)
        self.assertIn('listFindNoCase("first,last", trim(url.namesort))', r)
        self.assertIn('<cfset namesort = (session.contactNameSort EQ "last") ? "last" : "first" />', r)

    def test_contacts_page_has_the_toggle(self):
        page = src("include/contacts.cfm")
        self.assertIn('<cfinclude template="/include/contact_namesort.cfm" />', page)
        self.assertIn('&namesort=first" class="btn btn-sm #firstsort_btn#"', page)
        self.assertIn('&namesort=last" class="btn btn-sm #lastsort_btn#"', page)
        self.assertIn('urlEncodedFormat(bytag)', page[page.index("nameSortParams"):])


@skip_without_db
class AgainstMySql(unittest.TestCase):
    def test_sql_matches_the_mirror(self):
        names = [n for n, _ in CASES]
        union = " UNION ALL ".join("SELECT %s AS col1, %d AS i" % ("CONCAT('', %s)", i) for i, _ in enumerate(names))
        union = union % tuple("'" + n.replace("'", "''").replace("\\", "\\\\") + "'" for n in names)
        sql = "SELECT i, " + EXPECTED_SQL + " AS k FROM (" + union + ") t ORDER BY i"
        with dev_ro() as cur:
            cur.execute(sql)
            got = [r["k"] for r in cur.fetchall()]
        self.assertEqual(got, [k for _, k in CASES])


if __name__ == "__main__":
    unittest.main()

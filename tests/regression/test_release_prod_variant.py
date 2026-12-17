"""scripts/release/build_contact_info_prod.py builds the production contact page from the tracked
dev file. These checks run without the gitignored output, so a change to the dev file's Book gate
breaks the suite instead of silently producing a prod page that fails open."""
import difflib
import importlib.util
import os
import re
import unittest

from _tao import REPO, src

spec = importlib.util.spec_from_file_location(
    "build_contact_info_prod", os.path.join(REPO, "scripts", "release", "build_contact_info_prod.py"))
builder = importlib.util.module_from_spec(spec)
spec.loader.exec_module(builder)

DEV = "include/contact_info.cfm"


class BuildFromTrackedDevFile(unittest.TestCase):
    def setUp(self):
        self.dev = src(DEV)
        self.prod = builder.build(self.dev)

    def test_only_hard_false_book_assignments(self):
        self.assertEqual(re.findall(r"<cfset masterBookEnabled\s*=[^>]*>", self.prod),
                         ["<cfset masterBookEnabled = false>"] * 2)

    def test_keeps_the_2827_contactid_guard(self):
        for needle in ('getContactOwnerId(contactid = val(resolvedContactId))',
                       'data-contact-guard="not-found"',
                       "</cfif><!--- Ticket 2827: end of the valid-contact branch --->"):
            with self.subTest(needle=needle):
                self.assertEqual(self.prod.count(needle), self.dev.count(needle))
                self.assertEqual(self.prod.count(needle), 1)

    def test_everything_else_is_the_dev_file(self):
        banner = builder.BANNER.split("\n")
        prod_lines = self.prod.split("\n")
        n = builder.BANNER_AFTER_LINE
        self.assertEqual(prod_lines[n:n + len(banner)], banner)
        rest = prod_lines[:n] + prod_lines[n + len(banner):]
        removed, added = [], []
        for line in difflib.unified_diff(self.dev.split("\n"), rest, lineterm="", n=0):
            if line.startswith(("---", "+++", "@@")):
                continue
            (removed if line.startswith("-") else added).append(line[1:])
        self.assertEqual(sorted(removed), sorted(builder.DEV_GATE_COMMENT + [builder.DEV_GATE]))
        self.assertEqual(sorted(added), sorted(builder.PROD_GATE_COMMENT + [builder.PROD_GATE]))

    def test_refuses_a_changed_gate(self):
        changed = self.dev.replace(builder.DEV_GATE, '<cfset masterBookEnabled = true>')
        with self.assertRaises(builder.BuildError):
            builder.build(changed)

    def test_refuses_two_gates(self):
        doubled = self.dev.replace(builder.DEV_GATE, builder.DEV_GATE + "\n" + builder.DEV_GATE)
        with self.assertRaises(builder.BuildError):
            builder.build(doubled)


PATCH05 = "docs/runbooks/release-2.1.1.0.0/prod-patches/05-ContactService-a0f00d8e-2827.patch"


class ProdContactServicePatch(unittest.TestCase):
    """Patch 05 is the ContactService route when production still runs 6d738377. It must add
    getContactOwnerId exactly as dev has it and nothing from DIR-LNK WO-6/7/8."""

    def setUp(self):
        self.patch = src(PATCH05).replace("\r\n", "\n")
        self.added = [l[1:] for l in self.patch.split("\n") if l.startswith("+") and not l.startswith("+++")]
        self.removed = [l[1:] for l in self.patch.split("\n") if l.startswith("-") and not l.startswith("---")]

    def test_new_function_matches_dev_byte_for_byte(self):
        dev = src("services/ContactService.cfc").replace("\r\n", "\n")
        start = dev.index("<!--- Ticket 2827: owner of a contact")
        dev_fn = dev[start:dev.index("</cffunction>", start) + len("</cffunction>")]
        added = "\n".join(self.added)
        self.assertIn(dev_fn, added)
        self.assertIn('<cfquery name="local.qOwner" datasource=', dev_fn)

    def test_only_the_a0f00d8e_line_and_the_new_function(self):
        self.assertEqual(self.removed, ['<cfquery name="result" >'])
        changed_query = [l for l in self.added if l.startswith('<cfquery name="result"')]
        self.assertEqual(len(changed_query), 1)
        for marker in ("master", "Master", "primary_", "_src", "syncLinked", "updatePrimary"):
            with self.subTest(marker=marker):
                self.assertFalse([l for l in self.added if marker in l])
        self.assertEqual(self.patch.count("@@ "), 2)


PATCH06 = "docs/runbooks/release-2.1.1.0.0/prod-patches/06-ContactService-2833.patch"


class ProdContactServicePatch2833(unittest.TestCase):
    """Patch 06 stacks on patch 05 (production on 6d738377 only). It must change exactly the
    SELcontactdetails_24683 query line (#2833, dashboard My Team panel) and match dev byte for byte."""

    def setUp(self):
        self.patch = src(PATCH06).replace("\r\n", "\n")
        self.added = [l[1:] for l in self.patch.split("\n") if l.startswith("+") and not l.startswith("+++")]
        self.removed = [l[1:] for l in self.patch.split("\n") if l.startswith("-") and not l.startswith("---")]

    def test_one_line_in_the_my_team_query(self):
        self.assertEqual(self.patch.count("@@ "), 1)
        self.assertEqual(self.removed, ['<cfquery name="result" >'])
        self.assertEqual(len(self.added), 1)
        self.assertIn('name="SELcontactdetails_24683"', self.patch)

    def test_added_line_matches_dev(self):
        dev = src("services/ContactService.cfc").replace("\r\n", "\n")
        fn = dev.index('name="SELcontactdetails_24683"')
        dev_line = "<cfquery" + dev[fn:].split("<cfquery", 1)[1].split("\n", 1)[0]
        self.assertEqual(self.added[0], dev_line)
        self.assertIn("datasource=", dev_line)


if __name__ == "__main__":
    unittest.main()

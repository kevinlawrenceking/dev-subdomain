"""Ticket 2557: a Direct Booking (no appointment) must still get a project date."""
import unittest

from _tao import cf_function, src

SVC = "services/AuditionProjectService.cfc"


class DirectBookingDate(unittest.TestCase):
    def test_blank_event_date_falls_back_to_creation_date(self):
        body = cf_function(src(SVC), "INSaudprojects_24585")
        cols = body[body.index("INSERT INTO audprojects"):body.index(") VALUES (")]
        self.assertLess(cols.index("audprojectdate"), cols.index("projdate"))
        vals = body[body.index(") VALUES ("):]
        # Ticket 2832 replaced isDate() with the strict check; blank still takes the fallback.
        self.assertIn("checkIsoDate(input = arguments.new_eventStart, allowBlank = true)", body)
        dated = vals[vals.index("<cfif NOT local.dateCheck.blank>"):vals.index("</cfif>")]
        with_date, without = dated.split("<cfelse>")
        self.assertEqual(with_date.count('cfsqltype="CF_SQL_DATE" value="#arguments.new_eventStart#"'), 2)
        self.assertEqual([ln.strip() for ln in without.strip().splitlines()], ["NOW(),", "CURDATE()"])

    def test_direct_booking_creates_no_appointment(self):
        h = src("include/audition-add2.cfm")
        guarded = h[h.index("<cfif isdirect NEQ 1>"):]
        self.assertLess(guarded.index("auditions_ins.cfm"), guarded.index("</cfif>"))
        self.assertEqual(h.count("auditions_ins.cfm"), 1)
        self.assertIn("new_eventStart = new_eventStart", src("include/qry/audprojects_ins_399_1.cfm"))


if __name__ == "__main__":
    unittest.main()

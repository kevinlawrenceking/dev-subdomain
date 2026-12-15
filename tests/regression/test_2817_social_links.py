"""Tickets 2817 / 2825: social profile links on a relationship can be edited and deleted.

Fix #1653 skipped every Social Profile item that also shows as a branded icon, and that skipped
row held the only edit pencil, so branded social links could not be edited or deleted. The fix
keeps the duplicate URL text suppressed but renders the type label with its edit pencil, and
gates the edit form and its update/delete handler on item ownership.
"""
import re
import unittest

from _tao import src, strip_cf_comments, cf_function, cfqueries, unparameterized_hashes


def social_block(pane):
    start = pane.index('<cfif ActiveCategories.valueCategory is "Social Profile"')
    return pane[start:pane.index("</cfif>\n</cfif>", start) + len("</cfif>\n</cfif>")]


class ContactPaneSocialProfiles(unittest.TestCase):
    def setUp(self):
        self.block = strip_cf_comments(social_block(src("include/contact_pane.cfm")))

    def test_duplicate_url_text_is_still_suppressed_for_branded_items(self):
        self.assertIn("<cfset _skipBrandedIcon = true>", self.block)
        not_skipped, branded = self.block.split("<cfelse>", 1)
        self.assertIn("<cfif NOT _skipBrandedIcon>", not_skipped)
        self.assertIn('href="#valuetext#"', not_skipped)
        self.assertNotIn("valuetext", branded, "branded entries must not repeat the URL text")

    def test_branded_items_get_the_type_label_and_edit_pencil(self):
        branded = self.block.split("<cfelse>", 1)[1]
        self.assertIn("encodeForHTML(valuetype)", branded)
        self.assertIn('data-bs-target="##remoteUpdateC#itemid#"', branded)
        self.assertIn("mdi-square-edit-outline", branded)

    def test_unbranded_items_keep_their_edit_pencil(self):
        not_skipped = self.block.split("<cfelse>", 1)[0]
        self.assertIn('data-bs-target="##remoteUpdateC#itemid#"', not_skipped)

    def test_every_item_has_an_edit_modal_on_the_contact_page(self):
        # The modal the pencil opens is rendered for every live item of the contact (cu query),
        # branded or not, so the pencil always has a target.
        info = src("include/contact_info.cfm")
        self.assertIn('<cfinclude template="/include/qry/cu_83_1.cfm" />', info)
        self.assertRegex(info, r'<cfloop query="cu">\s*<script>')
        self.assertIn('id="remoteUpdate<cfoutput>C#cu.itemid#</cfoutput>"', info)


class EditAndDeleteAreOwnerOnly(unittest.TestCase):
    def test_service_checks_the_contact_owner(self):
        body = cf_function(src("services/ContactItemService.cfc"), "getOwnedItemContactId")
        queries = list(cfqueries(body))
        self.assertEqual(len(queries), 1)
        sql = queries[0][1]
        self.assertEqual(unparameterized_hashes(sql), [])
        self.assertRegex(sql, r"FROM contactitems i\s+INNER JOIN contactdetails d ON d.contactid = i.contactid")
        self.assertIn("i.itemid = <cfqueryparam", sql)
        self.assertIn("d.userid = <cfqueryparam", sql)

    def _guard_precedes(self, text, first_use):
        guard = text.index("getOwnedItemContactId(itemid=val(itemid), userid=val(session.userid))")
        self.assertLess(guard, text.index(first_use))
        self.assertIn("<cfif ownedContactId EQ 0>", text)

    def test_update_handler_is_gated_before_any_write(self):
        text = strip_cf_comments(src("include/remoteUpdateCUpdate.cfm"))
        self._guard_precedes(text, "/include/qry/insert_262_1.cfm")
        self._guard_precedes(text, "/include/qry/update_262_5.cfm")
        blocked = text[text.index("<cfif ownedContactId EQ 0>"):]
        self.assertRegex(blocked[:400], r'<cflocation url="/app/contacts/"')
        # Redirect back to the item's own contact, not to a posted contactid.
        self.assertIn("<cfset contactid = ownedContactId />", text)

    def test_edit_form_is_gated_before_reading_the_item(self):
        text = strip_cf_comments(src("include/remoteUpdateC.cfm"))
        self._guard_precedes(text, "/include/qry/details_261_1.cfm")

    def test_delete_is_still_a_soft_delete_hidden_by_the_view(self):
        form = src("include/remoteUpdateC.cfm")
        self.assertIn('name="deleteitem"', form)
        body = cf_function(src("services/ContactItemService.cfc"), "UPDcontactitems_24178")
        self.assertRegex(body, r"arguments\.deleteitem>\s*,\s*isdeleted = 1")
        icons = cf_function(src("services/ContactItemService.cfc"), "getSocialIcons")
        # contactitems is a view over contactitems_tbl WHERE IsDeleted = 0, so a deleted item
        # leaves both the icon row and the pane.
        self.assertRegex(icons, r"FROM\s+contactitems i\b")


if __name__ == "__main__":
    unittest.main()

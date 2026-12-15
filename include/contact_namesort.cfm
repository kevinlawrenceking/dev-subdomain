<!--- Ticket 2823: which key the relationship lists sort names by ("first" = full name as
      typed, the existing behaviour; "last" = derived last name). The choice is kept in the
      session so the table, the gallery and their tab, tag and import links all follow it;
      ?namesort=first|last changes it. Any other value is ignored. --->
<cfparam name="session.contactNameSort" default="first" />
<cfif structKeyExists(url, "namesort") AND listFindNoCase("first,last", trim(url.namesort))>
    <cfset session.contactNameSort = lCase(trim(url.namesort)) />
</cfif>
<cfset namesort = (session.contactNameSort EQ "last") ? "last" : "first" />

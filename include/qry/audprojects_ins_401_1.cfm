<cfinclude template="/include/perfcount.cfm" />
<cfset AuditionProjectService = request.svc("AuditionProjectService")>

<!--- Default handling for fetch variables --->
<cfif NOT len(trim(new_projName))><cfset new_projName = ""></cfif>
<cfif NOT len(trim(new_projDescription))><cfset new_projDescription = ""></cfif>
<cfif NOT len(trim(new_unionID))><cfset new_unionID = 0></cfif>
<cfif NOT len(trim(new_networkID))><cfset new_networkID = 0></cfif>
<cfif NOT len(trim(new_toneID))><cfset new_toneID = 0></cfif>
<cfif NOT len(trim(new_contractTypeID))><cfset new_contractTypeID = 0></cfif>
<cfif NOT len(trim(new_contactid))><cfset new_contactid = 0></cfif>
<cfif NOT len(trim(new_payrate))><cfset new_payrate = ""></cfif>
<cfif NOT len(trim(new_buyout))><cfset new_buyout = ""></cfif>
<!--- Additional booking form parameters --->
<!--- Ticket 2132: a missing income type means "leave it unchanged" (-1), never force w2 (1). --->
<cfif NOT len(trim(new_incometypeid)) OR NOT isNumeric(new_incometypeid)><cfset new_incometypeid = -1></cfif>
<cfif NOT len(trim(new_netincome))><cfset new_netincome = ""></cfif>
<cfif NOT len(trim(new_paycycleid))><cfset new_paycycleid = 0></cfif>
<!--- 
<cfif NOT len(trim(new_conflict_notes))><cfset new_conflict_notes = ""></cfif>
<cfif NOT len(trim(new_conflict_enddate))><cfset new_conflict_enddate = ""></cfif>

--->


<!--- Call the function --->
<cfset AuditionProjectService.UPDaudprojects_24586(
    new_projName = new_projName,
    new_projDescription = new_projDescription,
    new_unionID = new_unionID,
    new_networkID = new_networkID,
    new_toneID = new_toneID,
    new_contractTypeID = new_contractTypeID,
    new_contactid = new_contactid,
    new_payrate = new_payrate,
    new_buyout = new_buyout,
    new_incometypeid = new_incometypeid,
    new_netincome = new_netincome,
    new_paycycleid = new_paycycleid,
    <!---
    new_conflict_notes = new_conflict_notes,
    new_conflict_enddate = new_conflict_enddate,
    --->
    new_audprojectID = new_audprojectID
)>

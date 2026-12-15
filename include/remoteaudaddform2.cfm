<!--- This ColdFusion page processes audition locations and project details based on the provided parameters. --->

<!--- Ticket 2832: strict date check before any write (the custom location insert below is
      the first one). Blank stays allowed: EventService stores the no-date sentinel for it. --->
<cfparam name="form.new_eventStart" default="" />
<cfset dateCheck = request.svc("DateValidationService").checkIsoDate(input = form.new_eventStart, allowBlank = true) />
<cfif NOT dateCheck.valid>
    <cfset request.fieldErrors = [ { field: "new_eventStart", label: "Start Date", message: dateCheck.message, value: trim(form.new_eventStart) } ] />
    <cflog file="audition_date_validation" type="warning" text="Rejected audition round add date for user #val(session.userid)#: #left(trim(form.new_eventStart), 50)#" />
    <cfinclude template="/include/form_field_error.cfm" />
</cfif>
<cfset new_eventStart = dateCheck.value />

<cfif #new_audlocid# is "custom">
    <!--- Check if the new audition location ID is custom and include the relevant query. --->
    <cfinclude template="/include/qry/audlocations_ins_218_1.cfm" />
</cfif>

<!--- Include the project query to retrieve project details. --->
<cfinclude template="/include/qry/findproject_218_2.cfm" />

<cfset new_projname = findproject.projname />
<cfset new_projdescription = findproject.projdescription />
<cfset new_contactid = findproject.contactid />

<!--- Include the auditions insert query. --->
<cfinclude template="/include/qry/auditions_ins.cfm" />

<!--- Prepare the return URL for redirection after processing. --->
<cfoutput>
    <cfset returnurl = "/app/audition/?audprojectid=#audprojectid#&eventid=#new_eventid#&secid=#secid#&focusid=#focusid#" />
</cfoutput>

<!--- Redirect to the prepared return URL. --->
<cflocation url="#returnurl#" />

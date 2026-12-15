<!--- This ColdFusion page processes audition details and updates event information based on specific conditions. --->

<cfparam name="NEW_AUDBOOKTYPEID" default="0" />
<cfparam name="essence" default="" />

<!--- Ticket 2832: strict date check before any write. The update form always sends the date
      and EventService.UPDevents_24557 takes it as type="date", so blank is required here
      (it used to end in an application exception instead of a message). --->
<cfparam name="form.new_eventStart" default="" />
<cfset dateCheck = request.svc("DateValidationService").checkIsoDate(input = form.new_eventStart, allowBlank = false) />
<cfif NOT dateCheck.valid>
    <cfset request.fieldErrors = [ { field: "new_eventStart", label: "Start Date / Due Date", message: dateCheck.message, value: trim(form.new_eventStart) } ] />
    <cflog file="audition_date_validation" type="warning" text="Rejected audition round update date for user #val(session.userid)#: #left(trim(form.new_eventStart), 50)#" />
    <cfinclude template="/include/form_field_error.cfm" />
</cfif>
<cfset new_eventStart = dateCheck.value />

<!--- Include the initial query for finding records --->
<cfinclude template="/include/qry/FIND_222_1.cfm" />

<!--- Check conditions for CustomPlatform and handle accordingly --->
<cfif #new_audPlatformid# is "CustomPlatform" and #CustomPlatform# is not "" and #find.recordcount# is "0">
    <cfinclude template="/include/qry/insert_28_11.cfm" />
    <cfset new_audPlatformid = resultx />
<cfelseif #new_audplatformid# is "CustomPlatform" and #CustomPlatform# is not "" and #find.recordcount# is "1">
    <cfset new_audPlatformid = find.audplatformid />
<cfelseif #new_audplatformid# is "CustomPlatform" and #CustomPlatform# is "">
    <cfset new_audPlatformid = old_audplatformid />
</cfif>

<!--- Include additional queries for auditions and event activation --->
<cfinclude template="/include/qry/auditions_upd.cfm" />
<cfinclude template="/include/qry/activate_222_3.cfm" />

<cfinclude template="/include/qry/auditionDetails_222_5.cfm" />
<cfinclude template="/include/qry/projectDetails_222_6.cfm" />

<!--- Set variables based on audition and project details --->
<cfset new_audtypeid = auditionDetails.audtypeid />
<cfset new_audLocation = auditionDetails.audLocation />
<cfset new_audlocid = auditionDetails.audlocid />
<cfset new_eventStart = auditionDetails.eventStart />
<cfset new_eventStartTime = auditionDetails.eventStartTime />
<cfset new_eventStopTime = auditionDetails.eventStopTime />
<cfset new_contactid = projectDetails.contactid />
<cfset new_projname = projectDetails.projName />
<cfset new_projDescription = projectDetails.projDescription />

<!---<cfinclude template="/include/qry/FindEvent_222_4.cfm" /> --->

<!--- Prepare return URL for redirection --->
<cfoutput>
    <cfset returnurl = "/app/audition/?audprojectid=#audprojectid#&secid=#secid#" />
</cfoutput>

<!--- Redirect to the return URL --->
<cflocation url="#returnurl#" />


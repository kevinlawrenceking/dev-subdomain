<!--- This ColdFusion page handles the insertion and updating of audition-related data based on custom tone and network IDs. --->

<!--- Ticket 2132.
      - The Project Update modal saves over AJAX (X-Requested-With) and gets JSON back, so a
        rejected save keeps the modal open with the user's input. A plain POST still redirects
        on success.
      - Both paths: the session user must own the project, input is validated and a role row
        must exist for pay fields BEFORE anything is written, and every write runs in one
        transaction. A write failure or a pay-rate readback mismatch rolls all of it back. --->
<cfset isAjaxSave = (structKeyExists(cgi, "HTTP_X_REQUESTED_WITH") AND lcase(cgi.HTTP_X_REQUESTED_WITH) EQ "xmlhttprequest") />

<cfparam name="new_payrate" default="" />
<cfparam name="new_netincome" default="" />
<cfparam name="new_buyout" default="" />
<cfparam name="new_incometypeid" default="" />
<cfparam name="audprojectid" default="" />
<cfparam name="secid" default="" />

<cfset saveStatus = 200 />
<cfset saveMessage = "" />
<cfset saveErrors = {} />

<!--- 1. Session --->
<cfif NOT structKeyExists(session, "userid") OR NOT isNumeric(session.userid) OR val(session.userid) LTE 0>
    <cfset saveStatus = 401 />
    <cfset saveMessage = "Your session expired. Reload the page and sign in again." />
</cfif>

<!--- 2. Input --->
<cfif saveStatus EQ 200>
    <cfif NOT isValid("integer", audprojectid) OR val(audprojectid) LTE 0>
        <cfset saveErrors["audprojectid"] = "This audition could not be identified. Close the window and try again." />
    </cfif>
    <cfif len(trim(new_payrate)) AND NOT reFind("^[0-9]{1,14}(\.[0-9]{1,2})?$", trim(new_payrate))>
        <cfset saveErrors["new_payrate"] = "Payrate must be a number with up to two decimal places, for example 125.50." />
    </cfif>
    <cfif len(trim(new_netincome)) AND NOT reFind("^[0-9]{1,14}(\.[0-9]{1,2})?$", trim(new_netincome))>
        <cfset saveErrors["new_netincome"] = "Net Income must be a number with up to two decimal places." />
    </cfif>
    <cfif len(trim(new_buyout)) AND NOT reFind("^[0-9]{1,14}(\.[0-9]{1,2})?$", trim(new_buyout))>
        <cfset saveErrors["new_buyout"] = "Buyout must be a number." />
    </cfif>
    <cfif NOT structIsEmpty(saveErrors)>
        <cfset saveStatus = 400 />
        <cfset saveMessage = "Please correct the highlighted fields. Nothing was saved." />
    </cfif>
</cfif>

<!--- 3. Ownership (session user only; never a posted userid) and role row --->
<cfif saveStatus EQ 200>
    <cfquery name="ownedProject" datasource="#application.dsn#">
        SELECT p.audprojectid,
               (SELECT COUNT(*) FROM audroles r WHERE r.audprojectid = p.audprojectid) AS roleRows
        FROM audprojects p
        WHERE p.audprojectid = <cfqueryparam value="#val(audprojectid)#" cfsqltype="cf_sql_integer">
          AND p.userid = <cfqueryparam value="#val(session.userid)#" cfsqltype="cf_sql_integer">
    </cfquery>
    <cfif ownedProject.recordcount EQ 0>
        <cfset saveStatus = 403 />
        <cfset saveMessage = "This audition could not be found in your account. Nothing was saved." />
        <cflog file="TAO_payrate" type="warning"
               text="Project Update refused (not owner): audprojectid=#val(audprojectid)# userid=#val(session.userid)#" />
    <cfelseif val(ownedProject.roleRows) EQ 0 AND (len(trim(new_payrate)) OR len(trim(new_netincome)) OR len(trim(new_buyout)))>
        <!--- Pay fields live on audroles. With no role row the update would silently change nothing. --->
        <cfset saveStatus = 409 />
        <cfset saveMessage = "Nothing was saved. This audition has no role record, so Payrate, Net Income and Buyout cannot be stored on it yet. Please contact support." />
        <cfset saveErrors["new_payrate"] = "This audition has no role record to hold a Payrate." />
        <cflog file="TAO_payrate" type="warning"
               text="Project Update refused (no audroles row): audprojectid=#val(audprojectid)# userid=#val(session.userid)#" />
    </cfif>
</cfif>

<!--- 4. All writes in one transaction --->
<cfif saveStatus EQ 200>
    <cftry>
        <cftransaction>

            <cfif #new_toneid# is "Custom">
                <!--- Check if the tone ID is custom and not empty --->
                <cfif #Custom# is not "">
                    <cfinclude template="/include/qry/insert_277_1.cfm" />
                <cfelse>
                    <cfset new_toneid = old_toneid />
                </cfif>
            </cfif>

            <cfif #new_networkid# is "CustomNetwork">
                <!--- Check if the network ID is custom and not empty --->
                <cfif #CustomNetwork# is not "">
                    <cfinclude template="/include/qry/insert_277_2.cfm" />
                <cfelse>
                    <cfset new_networkid = old_networkid />
                </cfif>
            </cfif>

            <cfset new_audprojectid = audprojectid />
            <cfinclude template="/include/qry/find_new_277_3.cfm" />

            <cfif #find_new.recordcount# is "0">
                <!--- If no records found, insert audition contacts --->
                <cfinclude template="/include/qry/audcontacts_auditions_xref_ins.cfm" />
            </cfif>

            <cfif old_contactid neq new_contactid>
                <!--- If the old contact ID is different from the new one, delete the old contact --->
                <cfinclude template="/include/qry/del_277_4.cfm" />
            </cfif>

            <cfinclude template="/include/qry/audprojects_upd.cfm" />

            <!--- Read back inside the transaction: a pay rate that did not store as entered
                  rolls back the project update as well. --->
            <cfquery name="savedRole" datasource="#application.dsn#">
                SELECT audroleid, payrate, incometypeid
                FROM audroles
                WHERE audprojectid = <cfqueryparam value="#val(audprojectid)#" cfsqltype="cf_sql_integer">
                ORDER BY isDeleted, audroleid
                LIMIT 1
            </cfquery>
            <cfif len(trim(new_payrate))
                  AND (savedRole.recordcount EQ 0
                       OR NOT isNumeric(savedRole.payrate)
                       OR numberFormat(savedRole.payrate, "0.00") NEQ numberFormat(trim(new_payrate), "0.00"))>
                <cfthrow type="TAO.ProjectUpdate.PayrateMismatch"
                         message="Payrate was not stored as entered."
                         detail="audprojectid=#val(audprojectid)# roleRows=#savedRole.recordcount#" />
            </cfif>

        </cftransaction>

        <cfcatch type="any">
            <!--- The exception left the cftransaction block, so every write above is rolled back. --->
            <cfset saveStatus = 500 />
            <cfset saveTicketId = "" />
            <cfset saveFailType = cfcatch.type />
            <cflog file="TAO_payrate" type="error"
                   text="Project Update save rolled back: audprojectid=#val(audprojectid)# userid=#val(session.userid)# type=#saveFailType# err=#left(cfcatch.message, 300)#" />
            <cftry>
                <cfif structKeyExists(application, "services") AND structKeyExists(application.services, "errorService")>
                    <cfset saveTicketId = application.services.errorService.captureHandled(cfcatch, "project-update-save") />
                </cfif>
                <cfcatch type="any"></cfcatch>
            </cftry>
            <cfif saveFailType EQ "TAO.ProjectUpdate.PayrateMismatch">
                <cfset saveMessage = "Nothing was saved. The Payrate could not be stored as entered - please check it and try again." />
                <cfset saveErrors["new_payrate"] = "The Payrate could not be stored as entered." />
            <cfelse>
                <cfset saveMessage = "Nothing was saved because of an error. What you entered is still in this window - please try again." />
            </cfif>
            <cfif len(saveTicketId)>
                <cfset saveMessage = saveMessage & " If it keeps happening, contact support and quote " & saveTicketId & "." />
            </cfif>
        </cfcatch>
    </cftry>
</cfif>

<cfset returnurl = "/app/audition/?audprojectid=#val(audprojectid)#&secid=#encodeForURL(secid)#" />

<!--- 5. Respond --->
<cfif isAjaxSave>
    <cfif saveStatus NEQ 200>
        <cfheader statuscode="#saveStatus#" />
    </cfif>
    <cfcontent type="application/json; charset=utf-8" reset="true" /><cfoutput>#serializeJSON({
        "success" = (saveStatus EQ 200),
        "message" = (saveStatus EQ 200 ? "Saved." : saveMessage),
        "errors" = saveErrors,
        "data" = (saveStatus EQ 200
            ? { "redirect" = returnurl,
                "payrate" = (savedRole.recordcount AND isNumeric(savedRole.payrate) ? numberFormat(savedRole.payrate, "0.00") : ""),
                "incometypeid" = (savedRole.recordcount ? toString(savedRole.incometypeid) : "") }
            : {})
    })#</cfoutput><cfabort />
</cfif>

<cfif saveStatus NEQ 200>
    <!--- Plain POST (no JavaScript): same refusal, shown as a simple page. --->
    <cfheader statuscode="#saveStatus#" />
    <cfcontent type="text/html; charset=utf-8" reset="true" />
    <cfoutput><!DOCTYPE html><html><head><title>Not saved</title></head>
    <body style="font-family:Arial,sans-serif;text-align:center;padding:60px 20px;color:##333">
    <h2 style="font-size:22px">Your changes were not saved</h2>
    <p style="font-size:15px;color:##666">#encodeForHTML(saveMessage)#</p>
    <p><a href="javascript:history.back()" style="color:##406E8E">Go Back</a></p>
    </body></html></cfoutput>
    <cfabort />
</cfif>

<cflocation url="#returnurl#" />

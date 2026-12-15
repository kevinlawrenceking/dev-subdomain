<!--- Ticket 2832: field-level validation response for full-page form posts.
      Caller sets request.fieldErrors = [ { label: "Start Date", message: "...", value: "..." } ]
      and includes this file before any write. Shows the messages and a way back to the form
      (browser history keeps what the user typed), then stops the request. Status stays 200 on
      purpose: IIS custom error pages can replace a 4xx body and hide the message. --->
<cfparam name="request.fieldErrors" default="#arrayNew(1)#" />
<cfcontent reset="true" type="text/html; charset=utf-8" />
<cfoutput><!DOCTYPE html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1.0">
<meta name="robots" content="noindex">
<title>Please correct the form</title>
<style>
    body { font-family: -apple-system, "Segoe UI", Roboto, Arial, sans-serif; background: ##f5f6f8; color: ##343a40; margin: 0; }
    .box { max-width: 560px; margin: 60px auto; background: ##fff; border-radius: 6px; padding: 28px 32px; box-shadow: 0 1px 4px rgba(0,0,0,.08); }
    h1 { font-size: 1.25rem; margin: 0 0 16px; }
    .field { border-left: 3px solid ##f1556c; padding: 6px 12px; margin-bottom: 12px; }
    .field strong { display: block; }
    .field .entered { color: ##6c757d; font-size: .875rem; }
    .back { display: inline-block; margin-top: 8px; padding: 8px 16px; background: ##406e8e; color: ##fff; border-radius: 4px; text-decoration: none; }
</style>
</head>
<body>
<div class="box" role="alert">
    <h1>Nothing was saved. Please correct the following:</h1>
    <cfloop array="#request.fieldErrors#" index="fe">
        <div class="field" data-field="#encodeForHTMLAttribute(structKeyExists(fe, 'field') ? fe.field : '')#">
            <strong>#encodeForHTML(fe.label)#</strong>
            #encodeForHTML(fe.message)#
            <cfif structKeyExists(fe, "value") AND len(fe.value)>
                <div class="entered">You entered: #encodeForHTML(left(fe.value, 50))#</div>
            </cfif>
        </div>
    </cfloop>
    <a class="back" href="javascript:history.back()">Back to the form</a>
</div>
</body>
</html></cfoutput>
<cfabort />

<cfcomponent output="false" hint="TAO-SPEC-2026-005: Centralized error management service. Application-scoped singleton.">

  <!--- ==================== CONSTRUCTOR ==================== --->

  <cffunction name="init" access="public" returntype="ErrorService" output="false"
              hint="Store config in variables scope (immutable after init). Returns this.">
    <cfargument name="dsn" type="string" required="true" />
    <cfargument name="fromEmail" type="string" required="true" />
    <cfargument name="toEmail" type="string" required="true" />
    <cfargument name="bccEmail" type="string" required="false" default="" />
    <cfargument name="ccEmail" type="string" required="false" default="" />
    <cfargument name="appName" type="string" required="false" default="TAO" />

    <cfset variables.dsn = arguments.dsn />
    <cfset variables.fromEmail = arguments.fromEmail />
    <cfset variables.toEmail = arguments.toEmail />
    <cfset variables.bccEmail = arguments.bccEmail />
    <cfset variables.ccEmail = arguments.ccEmail />
    <cfset variables.appName = arguments.appName />

    <cfreturn this />
  </cffunction>

  <!--- ==================== PUBLIC METHODS ==================== --->

  <cffunction name="handleError" access="public" returntype="struct" output="false"
              hint="Single entry point. Generates ticket, persists, emails, returns {ticketId, message, isAjax}.">
    <cfargument name="exception" required="true" />
    <cfargument name="eventName" type="string" required="false" default="" />
    <cfargument name="cfContext" type="string" required="false" default="app" />

    <cfscript>
      var ticketId = generateTicketId();
      var isAjax = isAjaxRequest();
      var safeMessage = "An unexpected error occurred. Please try again or contact support.";

      // Build full diagnostics
      var diagnostics = buildDiagnostics(arguments.exception, arguments.eventName, arguments.cfContext);
      diagnostics.ticketId = ticketId;

      // Persist to database (try/catch inside). Returns error_tickets.id (0 on failure).
      var errorRowId = persistTicket(diagnostics);
      var dbSuccess = (errorRowId GT 0);

      // Create support ticket in tickets table; links tickets_tbl.errorid back to
      // the error_tickets row and sends the user "we're on it" initial email
      // (idempotent + 30-minute per-user cooldown enforced inside).
      createSupportTicket(diagnostics, errorRowId);

      // Send email notification (try/catch inside)
      var emailSuccess = sendErrorEmail(diagnostics);

      // Update email_sent flag if both DB and email succeeded
      if (dbSuccess AND emailSuccess) {
        try {
          queryExecute(
            "UPDATE error_tickets SET email_sent = 1 WHERE ticket_id = :tid",
            { tid = { value = ticketId, cfsqltype = "cf_sql_varchar" } },
            { datasource = variables.dsn }
          );
          if (structKeyExists(request, "perfSvcQueryCount")) request.perfSvcQueryCount++;
        } catch (any e) {
          cflog(file = "TAO_error_fallback", type = "warning",
                text = "Failed to update email_sent for " & ticketId & ": " & e.message);
        }
      }

      return {
        ticketId = ticketId,
        message = safeMessage,
        isAjax = isAjax
      };
    </cfscript>
  </cffunction>

  <cffunction name="captureHandled" access="public" returntype="string" output="false"
              hint="Persist an exception that a handler caught and answered itself (no onError, so it previously left only a cflog line). Writes error_tickets with cf_context='handled'. No support ticket, no user email, no admin email. Returns the ticket id, or '' on failure. Never throws.">
    <cfargument name="exception" required="true" />
    <cfargument name="context" type="string" required="false" default="" hint="Short handler label, e.g. updateprimary" />

    <cfscript>
      try {
        var diagnostics = buildDiagnostics(arguments.exception, arguments.context, "handled");
        diagnostics.ticketId = generateTicketId();
        // Nobody is emailed about a handled ticket, so keep only the userid for triage.
        diagnostics.userName  = "";
        diagnostics.userEmail = "";
        return (persistTicket(diagnostics) GT 0) ? diagnostics.ticketId : "";
      } catch (any e) {
        try {
          cflog(file = "TAO_error_fallback", type = "warning",
                text = "captureHandled failed (" & arguments.context & "): " & e.message);
        } catch (any e2) {}
        return "";
      }
    </cfscript>
  </cffunction>

  <!--- ==================== PRIVATE METHODS ==================== --->

  <cffunction name="generateTicketId" access="private" returntype="string" output="false">
    <cfreturn "ERR-" & Left(CreateUUID(), 8) />
  </cffunction>

  <cffunction name="unwrapCauseChain" access="private" returntype="struct" output="false"
              hint="Walks exception.rootCause / exception.cause chain up to depthCap. Handles both CF struct exceptions and raw java.lang.Throwable objects. Returns { root, chain, chainCount, truncated }. Never throws.">
    <cfargument name="exception" required="true" />
    <cfargument name="depthCap" type="numeric" required="false" default="5" />

    <cfscript>
      var emptyRoot = { type = "", message = "", detail = "", file = "", line = 0 };
      var result = { root = emptyRoot, chain = [], chainCount = 0, truncated = false };
      var deepest = emptyRoot;

      try {
        // Seed: pick first real cause off the outer exception.
        // Accept either a CF struct or a Java Throwable; isStruct() is false for Throwables.
        var current = "";
        try {
          if (structKeyExists(arguments.exception, "rootCause")) {
            current = arguments.exception.rootCause;
          } else if (structKeyExists(arguments.exception, "cause")) {
            current = arguments.exception.cause;
          }
        } catch (any eSeed) {
          // Outer exception may not support structKeyExists — try direct Throwable getCause().
          // getCause() returns Java null at the end of a chain. Assigning null straight to a
          // variable undefines it (enableNullSupport=false), so go through local + isNull.
          try {
            local.seedCause = arguments.exception.getCause();
            if (NOT isNull(local.seedCause)) { current = local.seedCause; }
          } catch (any eGet) {}
        }

        if (isSimpleValue(current)) {
          return result;
        }

        // Referential-identity cycle guard via System.identityHashCode.
        var sys = createObject("java", "java.lang.System");
        var visited = [];
        var depth = 0;

        while (NOT isSimpleValue(current) AND depth LT arguments.depthCap) {
          try {
            var hash = sys.identityHashCode(current);
            if (arrayContains(visited, hash)) { break; }
            arrayAppend(visited, hash);
          } catch (any eHash) { break; }

          var frame = { depth = depth, type = "", message = "", detail = "", file = "", line = 0 };

          // Type: CF struct has .type; Throwable needs getClass().getName().
          try {
            if (structKeyExists(current, "type") AND len(toString(current.type))) {
              frame.type = toString(current.type);
            } else {
              frame.type = current.getClass().getName();
            }
          } catch (any eType) {
            try { frame.type = current.getClass().getName(); } catch (any e2) {}
          }

          // Message: try struct access first, then getMessage().
          try {
            if (structKeyExists(current, "message")) {
              frame.message = Left(scrubSecrets(toString(current.message)), 2000);
            }
          } catch (any eMsg) {}
          if (NOT len(frame.message)) {
            try {
              var m = current.getMessage();
              if (NOT isNull(m)) { frame.message = Left(scrubSecrets(toString(m)), 2000); }
            } catch (any eGetMsg) {}
          }

          // Detail: CF-specific; plain Throwables don't have it.
          try {
            if (structKeyExists(current, "detail")) {
              frame.detail = Left(scrubSecrets(toString(current.detail)), 2000);
            }
          } catch (any eDet) {}

          // Tag context: prefer struct field; fall back to getTagContext() on CF exceptions.
          var tcArr = "";
          try {
            if (structKeyExists(current, "tagContext")) { tcArr = current.tagContext; }
          } catch (any eTc) {}
          if (isSimpleValue(tcArr)) {
            try { tcArr = current.getTagContext(); } catch (any eGetTc) {}
          }
          try {
            if (isArray(tcArr) AND arrayLen(tcArr) GTE 1 AND isStruct(tcArr[1])) {
              if (structKeyExists(tcArr[1], "template")) {
                frame.file = Left(toString(tcArr[1].template), 500);
              }
              if (structKeyExists(tcArr[1], "line") AND isNumeric(tcArr[1].line)) {
                frame.line = val(tcArr[1].line);
              }
            }
          } catch (any eTcRead) {}

          arrayAppend(result.chain, frame);
          deepest = {
            type    = frame.type,
            message = frame.message,
            detail  = frame.detail,
            file    = frame.file,
            line    = frame.line
          };
          depth = depth + 1;

          // Descend: try struct keys, then Throwable getCause().
          var nextCause = "";
          try {
            if (structKeyExists(current, "rootCause")) {
              nextCause = current.rootCause;
            } else if (structKeyExists(current, "cause")) {
              nextCause = current.cause;
            }
          } catch (any eDesc) {}
          if (isSimpleValue(nextCause)) {
            // Root-cause capture bug (found 2026-12-03): every chain ends with getCause() == null.
            // "nextCause = current.getCause()" then UNDEFINED nextCause, the isSimpleValue() below
            // threw, and the outer catch discarded the whole chain - so cause_chain and the real
            // root_cause_* were never stored for any ticket. Read through local + isNull instead.
            try {
              local.javaCause = current.getCause();
              if (NOT isNull(local.javaCause)) { nextCause = local.javaCause; }
            } catch (any eGetCause) {}
          }
          if (isSimpleValue(nextCause)) { break; }
          current = nextCause;
        }

        result.chainCount = arrayLen(result.chain);
        result.truncated  = (depth GTE arguments.depthCap AND NOT isSimpleValue(current));
        result.root       = deepest;
        return result;

      } catch (any e) {
        try {
          cflog(file = "TAO_error_fallback", type = "warning",
                text = "unwrapCauseChain failed: " & e.message);
        } catch (any eLog) {}
        // Keep whatever frames were collected before the failure instead of discarding them.
        try {
          result.chainCount = arrayLen(result.chain);
          result.root       = deepest;
          return result;
        } catch (any eKeep) {}
        return { root = { type = "", message = "", detail = "", file = "", line = 0 },
                 chain = [], chainCount = 0, truncated = false };
      }
    </cfscript>
  </cffunction>

  <cffunction name="buildDiagnostics" access="private" returntype="struct" output="false"
              hint="Assembles full diagnostic struct from exception, CGI, session, server scopes.">
    <cfargument name="exception" required="true" />
    <cfargument name="eventName" type="string" required="true" />
    <cfargument name="cfContext" type="string" required="true" />

    <cfscript>
      var diag = {};

      // Error details
      diag.errorType = structKeyExists(arguments.exception, "type") ? arguments.exception.type : "";
      diag.errorMessage = structKeyExists(arguments.exception, "message") ? Left(arguments.exception.message, 2000) : "";
      diag.errorDetail = structKeyExists(arguments.exception, "detail") ? Left(arguments.exception.detail, 2000) : "";

      // Stack trace
      diag.stackTrace = structKeyExists(arguments.exception, "stackTrace") ? arguments.exception.stackTrace : "";

      // Tag context (serialize to JSON)
      diag.tagContext = "";
      if (structKeyExists(arguments.exception, "tagContext") AND isArray(arguments.exception.tagContext)) {
        try {
          diag.tagContext = serializeJSON(arguments.exception.tagContext);
        } catch (any e) {
          diag.tagContext = "Error serializing tagContext: " & e.message;
        }
      }

      // SQL (sanitized — strip literals, preserve structure)
      diag.sqlStatement = "";
      if (structKeyExists(arguments.exception, "sql") AND len(trim(arguments.exception.sql))) {
        diag.sqlStatement = sanitizeSql(arguments.exception.sql);
      }

      // Root cause chain (TAO-SPEC-2026-005 Phase 2). Unwrap is best-effort;
      // helper swallows its own errors so capture never breaks capture.
      var causeData = unwrapCauseChain(arguments.exception);
      diag.rootCauseType    = causeData.root.type;
      diag.rootCauseMessage = causeData.root.message;
      diag.rootCauseDetail  = causeData.root.detail;
      diag.rootCauseFile    = causeData.root.file;
      diag.rootCauseLine    = causeData.root.line;
      diag.causeChain       = "";
      if (causeData.chainCount GT 0) {
        try {
          diag.causeChain = serializeJSON(causeData.chain);
        } catch (any e) {
          diag.causeChain = "Error serializing cause chain: " & e.message;
        }
      }
      diag.causeChainCount  = causeData.chainCount;
      diag.causeTruncated   = causeData.truncated;

      // A nested Java cause (e.g. java.sql.SQLException) carries no CF tag context. Fall back to
      // the outer exception's first frame so the ticket still names the first relevant file:line.
      if (causeData.chainCount GT 0 AND (NOT len(diag.rootCauseFile) OR val(diag.rootCauseLine) EQ 0)) {
        try {
          if (structKeyExists(arguments.exception, "tagContext")
              AND isArray(arguments.exception.tagContext)
              AND arrayLen(arguments.exception.tagContext) GTE 1
              AND isStruct(arguments.exception.tagContext[1])) {
            var outerFrame = arguments.exception.tagContext[1];
            if (structKeyExists(outerFrame, "template")) diag.rootCauseFile = Left(toString(outerFrame.template), 500);
            if (structKeyExists(outerFrame, "line") AND isNumeric(outerFrame.line)) diag.rootCauseLine = val(outerFrame.line);
          }
        } catch (any eOf) {}
      }

      // No cause chain (an unwrapped exception, e.g. a cfcatch passed straight in): the outer
      // exception IS the root cause. Without this every root_cause_* column persisted NULL and
      // the stored ticket lost the detail line that names e.g. the failing cfquery attribute.
      if (causeData.chainCount EQ 0) {
        diag.rootCauseType    = diag.errorType;
        diag.rootCauseMessage = scrubSecrets(diag.errorMessage);
        diag.rootCauseDetail  = scrubSecrets(diag.errorDetail);
        try {
          if (structKeyExists(arguments.exception, "tagContext")
              AND isArray(arguments.exception.tagContext)
              AND arrayLen(arguments.exception.tagContext) GTE 1
              AND isStruct(arguments.exception.tagContext[1])) {
            var rf = arguments.exception.tagContext[1];
            if (structKeyExists(rf, "template")) diag.rootCauseFile = Left(toString(rf.template), 500);
            if (structKeyExists(rf, "line") AND isNumeric(rf.line)) diag.rootCauseLine = val(rf.line);
          }
        } catch (any eRf) {}
        // onError hands us coldfusion.runtime.EventHandlerException ("Event handler exception.").
        // Prod stored no cause chain for any ticket Apr-Oct 2026, but the Java stack text always
        // carries the real cause as its LAST "Caused by:" line (e.g. QueryTag$InvalidTagAttribute
        // Exception, RequestTimedOutException). Prefer that over the wrapper.
        try {
          var cbLines = reMatch("Caused by: [^\r\n]+", diag.stackTrace);
          if (arrayLen(cbLines)) {
            var cb = trim(mid(cbLines[arrayLen(cbLines)], 12, 4000));
            var cbSep = find(": ", cb);
            diag.rootCauseType    = Left(cbSep ? left(cb, cbSep - 1) : cb, 255);
            diag.rootCauseMessage = cbSep ? scrubSecrets(mid(cb, cbSep + 2, len(cb))) : "";
          }
        } catch (any eCb) {}
      }

      // Synthesize a display message when raw is empty (e.g., java.lang.NullPointerException
      // whose getMessage() returns null). Prefer root cause; else first tag-context frame.
      if (NOT len(diag.errorMessage)) {
        if (len(diag.rootCauseMessage)) {
          diag.errorMessage = diag.rootCauseMessage;
        } else {
          var fbFile = "";
          var fbLine = "";
          if (len(diag.rootCauseFile) AND val(diag.rootCauseLine) GT 0) {
            fbFile = listLast(diag.rootCauseFile, "/\");
            fbLine = val(diag.rootCauseLine);
          } else if (structKeyExists(arguments.exception, "tagContext")
                     AND isArray(arguments.exception.tagContext)
                     AND arrayLen(arguments.exception.tagContext) GTE 1
                     AND isStruct(arguments.exception.tagContext[1])) {
            var tf = arguments.exception.tagContext[1];
            if (structKeyExists(tf, "template") AND len(tf.template)) fbFile = listLast(toString(tf.template), "/\");
            if (structKeyExists(tf, "line")) fbLine = toString(tf.line);
          }
          if (len(fbFile)) {
            diag.errorMessage = "(no message) at " & fbFile & (len(fbLine) AND fbLine NEQ "0" ? ":" & fbLine : "");
          } else {
            diag.errorMessage = "(no message - " & (len(diag.errorType) ? diag.errorType : "exception") & ")";
          }
        }
      }

      // Request context from CGI scope
      diag.scriptName = cgi.SCRIPT_NAME;
      diag.queryString = cgi.QUERY_STRING;
      diag.httpMethod = cgi.REQUEST_METHOD;
      diag.httpReferer = cgi.HTTP_REFERER;
      diag.remoteIp = cgi.REMOTE_ADDR;
      diag.userAgent = cgi.HTTP_USER_AGENT;
      diag.serverName = cgi.SERVER_NAME;

      // Form data (sensitive values redacted)
      diag.formData = redactFormScope();

      // User context (safe session reads — returns "" if session unavailable)
      diag.userId = safeSessionRead("userid");
      diag.userEmail = safeSessionRead("email");
      diag.userName = "";

      // Look up name/email from taousers if we have a userId
      if (len(diag.userId) AND isNumeric(diag.userId)) {
        var userInfo = lookupUser(val(diag.userId));
        diag.userName = userInfo.userName;
        if (NOT len(diag.userEmail)) {
          diag.userEmail = userInfo.userEmail;
        }
      }

      // CF and environment context
      diag.cfContext = arguments.cfContext;
      diag.eventName = arguments.eventName;
      diag.environment = variables.appName;

      diag.cfEngine = "";
      try {
        diag.cfEngine = server.coldfusion.productname & " " & server.coldfusion.productversion;
      } catch (any e) {
        diag.cfEngine = "Unknown";
      }

      // Raw exception reference for email template (tag context table, etc.)
      diag.exception = arguments.exception;

      return diag;
    </cfscript>
  </cffunction>

  <cffunction name="scrubSecrets" access="private" returntype="string" output="false"
              hint="Redacts credentials, CSRF/session tokens and sensitive FORM values from exception text before it is stored in root_cause_* / cause_chain. Never throws.">
    <cfargument name="text" type="string" required="true" />
    <cfscript>
      var out = arguments.text;
      var sensitivePattern = "(password|passwd|pwd|token|csrf|secret|creditcard|cc_|ssn|apikey)";
      try {
        if (NOT len(out)) { return out; }
        // key=value, key: value and "key":"value" pairs whose key looks sensitive
        out = reReplaceNoCase(out,
          "(\w*(password|passwd|pwd|token|csrf|secret|creditcard|ssn|api[_-]?key)\w*[""']?[ \t]*[=:][ \t]*[""']?)[^ \t\r\n""',;&)}\]]+",
          "\1[REDACTED]", "ALL");
        // Authorization headers: redact scheme and credential to end of line
        out = reReplaceNoCase(out, "(authorization[""']?[ \t]*[=:][ \t]*[""']?)[^\r\n""']+", "\1[REDACTED]", "ALL");
        // literal values of sensitive FORM fields submitted with this request
        try {
          for (var key in form) {
            if (reFindNoCase(sensitivePattern, key) AND isSimpleValue(form[key]) AND len(form[key]) GTE 6) {
              out = replaceNoCase(out, form[key], "[REDACTED]", "ALL");
            }
          }
        } catch (any eForm) {}
        // the session CSRF token, wherever it appears
        try {
          var tok = safeSessionRead("csrfToken");
          if (len(tok) GTE 6) { out = replaceNoCase(out, tok, "[REDACTED]", "ALL"); }
        } catch (any eTok) {}
        return out;
      } catch (any e) {
        return "[unavailable - redaction failed]";
      }
    </cfscript>
  </cffunction>

  <cffunction name="sanitizeSql" access="private" returntype="string" output="false"
              hint="Strips quoted string literals and numeric literals, replaces with ? placeholders.">
    <cfargument name="rawSql" type="string" required="true" />
    <cfscript>
      var result = arguments.rawSql;
      // Replace single-quoted string literals: 'anything' -> ?
      result = reReplace(result, "'[^']*'", "?", "ALL");
      // Replace standalone numeric literals
      result = reReplace(result, "\b\d+\.?\d*\b", "?", "ALL");
      return Left(result, 2000);
    </cfscript>
  </cffunction>

  <cffunction name="persistTicket" access="private" returntype="numeric" output="false"
              hint="INSERT into error_tickets. Returns the new error_tickets.id (0 on failure). Fallback: cflog.">
    <cfargument name="diagnostics" type="struct" required="true" />

    <cfset var insRes = "" />
    <cfset var d = arguments.diagnostics />
    <!--- Clamp every VARCHAR to its column width (2026-04-04 / 04-05 / 04-17 DDL). Under strict
          sql_mode one over-long value (e.g. a long Referer vs http_referer VARCHAR(2000)) fails the
          whole INSERT, and the ticket survives only as a TAO_error_fallback cflog line. --->
    <cfset d.errorType     = Left(d.errorType, 255) />
    <cfset d.rootCauseType = Left(d.rootCauseType, 255) />
    <cfset d.rootCauseFile = Left(d.rootCauseFile, 500) />
    <cfset d.scriptName    = Left(d.scriptName, 500) />
    <cfset d.httpMethod    = Left(d.httpMethod, 10) />
    <cfset d.httpReferer   = Left(d.httpReferer, 2000) />
    <cfset d.remoteIp      = Left(d.remoteIp, 45) />
    <cfset d.userName      = Left(d.userName, 255) />
    <cfset d.userEmail     = Left(d.userEmail, 255) />
    <cfset d.cfContext     = Left(d.cfContext, 20) />
    <cfset d.eventName     = Left(d.eventName, 100) />
    <cfset d.environment   = Left(d.environment, 10) />
    <cfset d.cfEngine      = Left(d.cfEngine, 100) />
    <cfset d.serverName    = Left(d.serverName, 255) />
    <cftry>
      <cfquery datasource="#variables.dsn#" result="insRes">
        INSERT INTO error_tickets (
          ticket_id, error_type, error_message, error_detail,
          root_cause_type, root_cause_message, root_cause_detail,
          root_cause_file, root_cause_line, cause_chain,
          stack_trace, tag_context, sql_statement,
          script_name, query_string, http_method, http_referer,
          remote_ip, user_agent, form_data,
          user_id, user_name, user_email,
          cf_context, event_name, environment, cf_engine, server_name,
          email_sent
        ) VALUES (
          <cfqueryparam value="#arguments.diagnostics.ticketId#" cfsqltype="cf_sql_varchar" />,
          <cfqueryparam value="#arguments.diagnostics.errorType#" cfsqltype="cf_sql_varchar" null="#NOT len(arguments.diagnostics.errorType)#" />,
          <cfqueryparam value="#arguments.diagnostics.errorMessage#" cfsqltype="cf_sql_longvarchar" null="#NOT len(arguments.diagnostics.errorMessage)#" />,
          <cfqueryparam value="#arguments.diagnostics.errorDetail#" cfsqltype="cf_sql_longvarchar" null="#NOT len(arguments.diagnostics.errorDetail)#" />,
          <cfqueryparam value="#arguments.diagnostics.rootCauseType#" cfsqltype="cf_sql_varchar" null="#NOT len(arguments.diagnostics.rootCauseType)#" />,
          <cfqueryparam value="#arguments.diagnostics.rootCauseMessage#" cfsqltype="cf_sql_longvarchar" null="#NOT len(arguments.diagnostics.rootCauseMessage)#" />,
          <cfqueryparam value="#arguments.diagnostics.rootCauseDetail#" cfsqltype="cf_sql_longvarchar" null="#NOT len(arguments.diagnostics.rootCauseDetail)#" />,
          <cfqueryparam value="#arguments.diagnostics.rootCauseFile#" cfsqltype="cf_sql_varchar" null="#NOT len(arguments.diagnostics.rootCauseFile)#" />,
          <cfqueryparam value="#arguments.diagnostics.rootCauseLine#" cfsqltype="cf_sql_integer" null="#(NOT isNumeric(arguments.diagnostics.rootCauseLine)) OR (val(arguments.diagnostics.rootCauseLine) EQ 0)#" />,
          <cfqueryparam value="#arguments.diagnostics.causeChain#" cfsqltype="cf_sql_longvarchar" null="#NOT len(arguments.diagnostics.causeChain)#" />,
          <cfqueryparam value="#arguments.diagnostics.stackTrace#" cfsqltype="cf_sql_longvarchar" null="#NOT len(arguments.diagnostics.stackTrace)#" />,
          <cfqueryparam value="#arguments.diagnostics.tagContext#" cfsqltype="cf_sql_longvarchar" null="#NOT len(arguments.diagnostics.tagContext)#" />,
          <cfqueryparam value="#arguments.diagnostics.sqlStatement#" cfsqltype="cf_sql_longvarchar" null="#NOT len(arguments.diagnostics.sqlStatement)#" />,
          <cfqueryparam value="#arguments.diagnostics.scriptName#" cfsqltype="cf_sql_varchar" null="#NOT len(arguments.diagnostics.scriptName)#" />,
          <cfqueryparam value="#arguments.diagnostics.queryString#" cfsqltype="cf_sql_longvarchar" null="#NOT len(arguments.diagnostics.queryString)#" />,
          <cfqueryparam value="#arguments.diagnostics.httpMethod#" cfsqltype="cf_sql_varchar" null="#NOT len(arguments.diagnostics.httpMethod)#" />,
          <cfqueryparam value="#arguments.diagnostics.httpReferer#" cfsqltype="cf_sql_varchar" null="#NOT len(arguments.diagnostics.httpReferer)#" />,
          <cfqueryparam value="#arguments.diagnostics.remoteIp#" cfsqltype="cf_sql_varchar" null="#NOT len(arguments.diagnostics.remoteIp)#" />,
          <cfqueryparam value="#arguments.diagnostics.userAgent#" cfsqltype="cf_sql_longvarchar" null="#NOT len(arguments.diagnostics.userAgent)#" />,
          <cfqueryparam value="#arguments.diagnostics.formData#" cfsqltype="cf_sql_longvarchar" null="#NOT len(arguments.diagnostics.formData)#" />,
          <cfqueryparam value="#arguments.diagnostics.userId#" cfsqltype="cf_sql_integer" null="#NOT len(arguments.diagnostics.userId) OR NOT isNumeric(arguments.diagnostics.userId)#" />,
          <cfqueryparam value="#arguments.diagnostics.userName#" cfsqltype="cf_sql_varchar" null="#NOT len(arguments.diagnostics.userName)#" />,
          <cfqueryparam value="#arguments.diagnostics.userEmail#" cfsqltype="cf_sql_varchar" null="#NOT len(arguments.diagnostics.userEmail)#" />,
          <cfqueryparam value="#arguments.diagnostics.cfContext#" cfsqltype="cf_sql_varchar" null="#NOT len(arguments.diagnostics.cfContext)#" />,
          <cfqueryparam value="#arguments.diagnostics.eventName#" cfsqltype="cf_sql_varchar" null="#NOT len(arguments.diagnostics.eventName)#" />,
          <cfqueryparam value="#arguments.diagnostics.environment#" cfsqltype="cf_sql_varchar" null="#NOT len(arguments.diagnostics.environment)#" />,
          <cfqueryparam value="#arguments.diagnostics.cfEngine#" cfsqltype="cf_sql_varchar" null="#NOT len(arguments.diagnostics.cfEngine)#" />,
          <cfqueryparam value="#arguments.diagnostics.serverName#" cfsqltype="cf_sql_varchar" null="#NOT len(arguments.diagnostics.serverName)#" />,
          <cfqueryparam value="0" cfsqltype="cf_sql_tinyint" />
        )
      </cfquery>
<cfif structKeyExists(request,"perfSvcQueryCount")><cfset request.perfSvcQueryCount++></cfif>

      <cflog file="TAO_error_tickets" type="error"
             text="Ticket #arguments.diagnostics.ticketId# persisted | #arguments.diagnostics.scriptName# | #Left(arguments.diagnostics.errorMessage, 200)#" />

      <cfreturn val(insRes.generatedKey) />

      <cfcatch>
        <cflog file="TAO_error_fallback" type="error"
               text="DB persist failed for #arguments.diagnostics.ticketId#: #cfcatch.message# | Original: #Left(arguments.diagnostics.errorMessage, 200)#" />

        <!--- Log full diagnostics to file since DB is unavailable --->
        <cftry>
          <cflog file="TAO_error_fallback" type="error"
                 text="FULL: #arguments.diagnostics.ticketId# | Type=#arguments.diagnostics.errorType# | Script=#arguments.diagnostics.scriptName# | User=#arguments.diagnostics.userId# | #Left(arguments.diagnostics.errorMessage, 500)#" />
          <cfcatch></cfcatch>
        </cftry>

        <cfreturn 0 />
      </cfcatch>
    </cftry>
  </cffunction>

  <cffunction name="createSupportTicket" access="private" returntype="void" output="false"
              hint="INSERT into tickets_tbl so the error appears in the TAO support ticket system; links errorid and triggers the user initial email.">
    <cfargument name="diagnostics" type="struct" required="true" />
    <cfargument name="errorRowId" type="numeric" required="false" default="0" />

    <cftry>
      <cfset var ticketName = arguments.diagnostics.ticketId & " - "
          & (len(arguments.diagnostics.rootCauseMessage)
                ? ((len(arguments.diagnostics.rootCauseType) ? arguments.diagnostics.rootCauseType & ": " : "")
                    & Left(arguments.diagnostics.rootCauseMessage, 200))
                : Left(arguments.diagnostics.errorMessage, 200)) />
      <cfset var ticketDetails = "Error Ticket: " & arguments.diagnostics.ticketId />
      <cfif len(arguments.diagnostics.rootCauseMessage)>
        <cfset ticketDetails = ticketDetails
            & chr(10) & "Root Cause Type: "    & arguments.diagnostics.rootCauseType
            & chr(10) & "Root Cause Message: " & Left(arguments.diagnostics.rootCauseMessage, 1000)
            & chr(10) & "Root Cause Detail: "  & Left(arguments.diagnostics.rootCauseDetail, 500)
            & chr(10) & "Root Cause File: "    & arguments.diagnostics.rootCauseFile
            & chr(10) & "Root Cause Line: "    & arguments.diagnostics.rootCauseLine
            & chr(10) & "--- Outer Exception ---" />
      </cfif>
      <cfset ticketDetails = ticketDetails
          & chr(10) & "Type: " & arguments.diagnostics.errorType
          & chr(10) & "Script: " & arguments.diagnostics.scriptName
          & chr(10) & "Query String: " & Left(arguments.diagnostics.queryString, 500)
          & chr(10) & "Message: " & Left(arguments.diagnostics.errorMessage, 1000)
          & chr(10) & "Detail: " & Left(arguments.diagnostics.errorDetail, 500) />
      <cfset var ticketUserId = (len(arguments.diagnostics.userId) AND isNumeric(arguments.diagnostics.userId)) ? val(arguments.diagnostics.userId) : 0 />

      <!---
        Resolve FK values inline so /app/admin-support-details/ INNER JOINs
        on pgpages / taousers_tbl succeed. Without this the ticket lands with
        pgid=0 / userid=0 and the details page throws (ERR-xxxxxxxx loop).
        pgid: prefer the admin-error-tickets page; fall back to any page.
        verid: latest active version (same query Application.cfc uses).
        userid: session user if it resolves; else the lowest userid in taousers_tbl.
      --->
      <!--- Write to the base table (tickets is a view over tickets_tbl WHERE IsDeleted=0).
            IsDeleted set explicitly to 0 so the row is visible through the view without
            relying on a column default. errorid links back to the error_tickets row so
            user-facing emails can quote the same ERR-xxxx reference shown on the error screen. --->
      <cfset var tr = "" />
      <cfquery datasource="#variables.dsn#" result="tr">
        INSERT INTO tickets_tbl (
          pgid, verid, ticketName, ticketdetails, tickettype, userid, ticketactive, ticketstring, errorid, IsDeleted
        )
        SELECT
          COALESCE(
            (SELECT pgid FROM pgpages WHERE pgDir = <cfqueryparam value="admin-error-tickets" cfsqltype="cf_sql_varchar" /> ORDER BY pgid LIMIT 1),
            (SELECT pgid FROM pgpages ORDER BY pgid LIMIT 1)
          ),
          (SELECT verid FROM taoversions ORDER BY isactive DESC, verid DESC LIMIT 1),
          <cfqueryparam value="#Left(ticketName, 255)#" cfsqltype="cf_sql_varchar" />,
          <cfqueryparam value="#ticketDetails#" cfsqltype="cf_sql_longvarchar" />,
          <cfqueryparam value="Error" cfsqltype="cf_sql_varchar" />,
          COALESCE(
            (SELECT userid FROM taousers_tbl WHERE userid = <cfqueryparam value="#ticketUserId#" cfsqltype="cf_sql_integer" /> LIMIT 1),
            (SELECT userid FROM taousers_tbl ORDER BY userid LIMIT 1)
          ),
          <cfqueryparam value="Y" cfsqltype="cf_sql_varchar" />,
          <cfqueryparam value="#Left(arguments.diagnostics.scriptName & '?' & arguments.diagnostics.queryString, 500)#" cfsqltype="cf_sql_varchar" />,
          <cfqueryparam value="#arguments.errorRowId#" cfsqltype="cf_sql_integer" null="#(arguments.errorRowId LE 0)#" />,
          <cfqueryparam value="0" cfsqltype="cf_sql_bit" />
      </cfquery>
<cfif structKeyExists(request,"perfSvcQueryCount")><cfset request.perfSvcQueryCount++></cfif>

      <cflog file="TAO_error_tickets" type="info"
             text="Support ticket created for #arguments.diagnostics.ticketId#" />

      <!--- Send the user "we're on it" initial email. Self-gated (user email present,
            per-ticket ackEmailSentAt claim, 30-minute per-user cooldown) and never
            throws -- a mail failure must not break ticket creation. --->
      <cfset var newTicketId = val(tr.generatedKey) />
      <cfif newTicketId GT 0>
        <cfset sendInitialUserEmail(arguments.diagnostics, newTicketId) />
      </cfif>

      <cfcatch>
        <cflog file="TAO_error_fallback" type="warning"
               text="Failed to create support ticket for #arguments.diagnostics.ticketId#: #cfcatch.message#" />
      </cfcatch>
    </cftry>
  </cffunction>

  <cffunction name="sendErrorEmail" access="private" returntype="boolean" output="false"
              hint="Renders email template via cfsavecontent, sends via cfmail. Returns true on success.">
    <cfargument name="diagnostics" type="struct" required="true" />

    <cftry>
      <!--- Determine subject prefix and recipient override based on environment --->
      <cfset var subjectPrefix = "[TAO Error]" />
      <cfset var effectiveToEmail = variables.toEmail />
      <cfif NOT findNoCase("app", cgi.SERVER_NAME)>
        <cfset subjectPrefix = "[DEV] [TAO Error]" />
        <!--- Override recipient to developer on non-prod — prevent support inbox noise --->
        <cfset effectiveToEmail = len(variables.bccEmail) ? variables.bccEmail : variables.toEmail />
      </cfif>

      <!--- Build subject line: [TAO Error] ERR-xxxxxxxx -- Type: First 80 chars of message --->
      <cfset var errorTypeLabel = "" />
      <cfif len(arguments.diagnostics.errorType)>
        <cfset errorTypeLabel = arguments.diagnostics.errorType & ": " />
      </cfif>
      <cfset var emailSubject = subjectPrefix & " " & arguments.diagnostics.ticketId
          & " " & chr(8212) & " " & errorTypeLabel & Left(arguments.diagnostics.errorMessage, 80) />

      <!--- Make diagnostics available to template via request scope (thread-safe) --->
      <cfset request._errorDiagnostics = arguments.diagnostics />

      <!--- Render email body from template --->
      <cfsavecontent variable="local.emailBody">
        <cfinclude template="/templates/email/error-ticket.cfm" />
      </cfsavecontent>

      <!--- Clean up request scope --->
      <cfset structDelete(request, "_errorDiagnostics") />

      <!--- Send --->
      <cfmail to="#effectiveToEmail#"
              from="#variables.fromEmail#"
              cc="#variables.ccEmail#"
              bcc="#variables.bccEmail#"
              subject="#emailSubject#"
              type="html"
              usessl="true"
              usetls="true">#local.emailBody#</cfmail>

      <cflog file="TAO_error_tickets" type="info"
             text="Email sent for #arguments.diagnostics.ticketId# to #effectiveToEmail#" />

      <cfreturn true />

      <cfcatch>
        <cflog file="TAO_error_email_fail" type="error"
               text="Email failed for #arguments.diagnostics.ticketId#: #cfcatch.message#" />
        <cfreturn false />
      </cfcatch>
    </cftry>
  </cffunction>

  <cffunction name="nonProdRecipient" access="private" returntype="string" output="false"
              hint="Non-prod recipient redirect: real user on prod (host 'app'), developer inbox otherwise.">
    <cfargument name="realEmail" type="string" required="true" />
    <cfreturn (findNoCase("app", cgi.SERVER_NAME) GT 0) ? arguments.realEmail : "kevinking7135@gmail.com" />
  </cffunction>

  <cffunction name="sendInitialUserEmail" access="private" returntype="void" output="false"
              hint="Sends the user-facing 'we received your issue' email once per ticket with a 30-minute per-user cooldown. Logs auto_ack_email_sent. Never throws.">
    <cfargument name="diagnostics" type="struct" required="true" />
    <cfargument name="ticketId" type="numeric" required="true" />

    <cfset var diag = arguments.diagnostics />
    <cfset var qCooldown = "" />
    <cfset var claim = "" />
    <cfset var effectiveTo = "" />
    <cfset var emailBody = "" />

    <cftry>
      <!--- Gate 1: need a resolvable user + email. Anonymous errors get no user mail. --->
      <cfif NOT len(trim(diag.userEmail)) OR NOT (len(diag.userId) AND isNumeric(diag.userId))>
        <cfreturn />
      </cfif>

      <!--- Gate 2: 30-minute per-user cooldown (context-agnostic: spans browser and
            AJAX auto-tickets). Identity via the distinct auto_ack_email_sent ticketslog
            marker; recency via tickets_tbl.ackEmailSentAt (a reliable DATETIME this flow
            sets) rather than the ticketslog timestamp column. --->
      <cfquery name="qCooldown" datasource="#variables.dsn#">
        SELECT COUNT(*) AS cnt
        FROM ticketslog_tbl tl
        INNER JOIN tickets_tbl t ON t.ticketID = tl.ticketid
        WHERE tl.userID = <cfqueryparam value="#val(diag.userId)#" cfsqltype="cf_sql_integer" />
          AND tl.ticketstatus = <cfqueryparam value="auto_ack_email_sent" cfsqltype="cf_sql_varchar" />
          AND t.ackEmailSentAt IS NOT NULL
          AND t.ackEmailSentAt >= (NOW() - INTERVAL 30 MINUTE)
      </cfquery>
<cfif structKeyExists(request,"perfSvcQueryCount")><cfset request.perfSvcQueryCount++></cfif>
      <cfif qCooldown.cnt GT 0>
        <cflog file="TAO_error_tickets" type="info"
               text="Initial user email suppressed (30-min cooldown) for user #val(diag.userId)# ticket #diag.ticketId#" />
        <cfreturn />
      </cfif>

      <!--- Gate 3: per-ticket claim. Set ackEmailSentAt only if still NULL; proceed only
            if this request won the claim (recordCount = 1). --->
      <cfquery result="claim" datasource="#variables.dsn#">
        UPDATE tickets_tbl
        SET ackEmailSentAt = NOW()
        WHERE ticketID = <cfqueryparam value="#arguments.ticketId#" cfsqltype="cf_sql_integer" />
          AND ackEmailSentAt IS NULL
      </cfquery>
<cfif structKeyExists(request,"perfSvcQueryCount")><cfset request.perfSvcQueryCount++></cfif>
      <cfif claim.recordCount NEQ 1>
        <cfreturn />
      </cfif>

      <!--- Send (non-prod recipient redirect). On failure: revert the claim, log, and do
            NOT write the marker, so the cooldown only counts successful sends. --->
      <cfset effectiveTo = nonProdRecipient(diag.userEmail) />
      <cftry>
        <cfset request._userInitialDiag = { ticketId = diag.ticketId, userName = diag.userName } />
        <cfsavecontent variable="emailBody">
          <cfinclude template="/templates/email/user-initial.cfm" />
        </cfsavecontent>
        <cfset structDelete(request, "_userInitialDiag") />

        <cfmail to="#effectiveTo#"
                from="#variables.fromEmail#"
                subject="We received your support request -- #diag.ticketId#"
                type="html"
                usessl="true"
                usetls="true">#emailBody#</cfmail>

        <cfquery datasource="#variables.dsn#">
          INSERT INTO ticketslog_tbl (tlogDetails, userID, ticketid, ticketstatus)
          VALUES (
            <cfqueryparam value="Auto error ack email sent to #effectiveTo# (#diag.ticketId#)" cfsqltype="cf_sql_varchar" />,
            <cfqueryparam value="#val(diag.userId)#" cfsqltype="cf_sql_integer" />,
            <cfqueryparam value="#arguments.ticketId#" cfsqltype="cf_sql_integer" />,
            <cfqueryparam value="auto_ack_email_sent" cfsqltype="cf_sql_varchar" />
          )
        </cfquery>
<cfif structKeyExists(request,"perfSvcQueryCount")><cfset request.perfSvcQueryCount++></cfif>

        <cflog file="TAO_error_tickets" type="info"
               text="Initial user email sent for #diag.ticketId# (ticket #arguments.ticketId#) to #effectiveTo#" />

        <cfcatch>
          <!--- Revert the claim so a later occurrence can retry --->
          <cftry>
            <cfquery datasource="#variables.dsn#">
              UPDATE tickets_tbl SET ackEmailSentAt = NULL
              WHERE ticketID = <cfqueryparam value="#arguments.ticketId#" cfsqltype="cf_sql_integer" />
            </cfquery>
            <cfcatch></cfcatch>
          </cftry>
          <cflog file="TAO_error_email_fail" type="error"
                 text="Initial user email failed for #diag.ticketId#: #cfcatch.message#" />
        </cfcatch>
      </cftry>

      <cfcatch type="any">
        <cflog file="TAO_error_fallback" type="warning"
               text="sendInitialUserEmail failed for ticket #arguments.ticketId#: #cfcatch.message#" />
      </cfcatch>
    </cftry>
  </cffunction>

  <cffunction name="isAjaxRequest" access="private" returntype="boolean" output="false"
              hint="Detects AJAX requests via headers, content type, and URL path.">
    <cfscript>
      // X-Requested-With header (jQuery and most AJAX libraries)
      if (structKeyExists(cgi, "HTTP_X_REQUESTED_WITH")
          AND lcase(cgi.HTTP_X_REQUESTED_WITH) eq "xmlhttprequest") {
        return true;
      }
      // Content-Type indicates JSON payload
      if (structKeyExists(cgi, "CONTENT_TYPE")
          AND findNoCase("application/json", cgi.CONTENT_TYPE)) {
        return true;
      }
      // Request path under /ajax/
      if (findNoCase("/ajax/", cgi.SCRIPT_NAME)) {
        return true;
      }
      // Accept header requests JSON response
      if (structKeyExists(cgi, "HTTP_ACCEPT")
          AND findNoCase("application/json", cgi.HTTP_ACCEPT)) {
        return true;
      }
      return false;
    </cfscript>
  </cffunction>

  <cffunction name="redactFormScope" access="private" returntype="string" output="false"
              hint="Serializes FORM scope with sensitive keys redacted.">
    <cfscript>
      var redacted = {};
      var sensitivePattern = "(?i)(password|passwd|pwd|token|csrf|secret|creditcard|cc_|ssn|apikey)";

      try {
        for (var key in form) {
          if (reFindNoCase(sensitivePattern, key)) {
            redacted[key] = "[REDACTED]";
          } else {
            redacted[key] = Left(form[key], 500);
          }
        }
        return serializeJSON(redacted);
      } catch (any e) {
        return "Error reading form scope";
      }
    </cfscript>
  </cffunction>

  <cffunction name="lookupUser" access="private" returntype="struct" output="false"
              hint="Queries taousers for name and email by userId. Returns struct with userName, userEmail.">
    <cfargument name="userId" type="numeric" required="true" />
    <cfset var result = { userName = "", userEmail = "" } />
    <cftry>
      <cfquery name="local.qUser" datasource="#variables.dsn#" maxrows="1">
        SELECT userFirstName, userLastName, userEmail
        FROM taousers
        WHERE userID = <cfqueryparam value="#arguments.userId#" cfsqltype="cf_sql_integer" />
      </cfquery>
<cfif structKeyExists(request,"perfSvcQueryCount")><cfset request.perfSvcQueryCount++></cfif>
      <cfif local.qUser.recordCount>
        <cfset result.userName = trim(local.qUser.userFirstName & " " & local.qUser.userLastName) />
        <cfset result.userEmail = local.qUser.userEmail />
      </cfif>
      <cfcatch>
        <cflog file="TAO_error_fallback" type="warning"
               text="lookupUser failed for userId #arguments.userId#: #cfcatch.message#" />
      </cfcatch>
    </cftry>
    <cfreturn result />
  </cffunction>

  <cffunction name="safeSessionRead" access="private" returntype="string" output="false"
              hint="Safely reads a session key. Returns empty string on any failure.">
    <cfargument name="key" type="string" required="true" />
    <cftry>
      <cfif structKeyExists(session, arguments.key)>
        <cfreturn toString(session[arguments.key]) />
      </cfif>
      <cfreturn "" />
      <cfcatch>
        <cfreturn "" />
      </cfcatch>
    </cftry>
  </cffunction>

</cfcomponent>

<cfcomponent displayname="PageAppLinks" >

<!---
    #2811 (ERR-35A07476): both link queries are cached, and both run on every app page
    (include/core.cfm). When ColdFusion cannot build its query cache the cached cfquery
    throws before the SQL runs, which took down every page. Each public function now runs
    the cached query first and, only for a cache infrastructure exception, runs the same
    SQL once without caching. Any other exception is rethrown unchanged.
    The uncached copy of each statement must stay identical to the cached copy
    (tests/regression/test_2811_cache_fallback.py checks this).
--->

<cffunction output="false" name="GetPageAppLinks" access="public" returntype="query" >
        <cfargument name="pgid" type="numeric" required="yes">

<cfset var FindLinksT = "">
<cfset var result = "">

<cftry>
<!--- PERF: Page layout links rarely change; cache for 30 minutes. --->
<!--- MIGRATE: In Go, this becomes a Redis-cached lookup keyed on pgid. --->
<cfquery result="result" name="FindLinksT" cachedwithin="#createTimeSpan(0,0,30,0)#">
            SELECT
                l.linkid,
                l.linkurl,
                l.linkname,
                l.linktype,
                l.link_no,
                l.linkloc_tb,
                l.pluginname,
                l.rel,
                l.hrefid
            FROM
                pgapplinks l
                INNER JOIN pgplugins p ON p.pluginName = l.pluginname
                INNER JOIN pgpagespluginsxref x ON x.pluginid = p.pluginid
                INNER JOIN pgpages g ON g.pgid = x.pgid
            WHERE
                g.pgid = <cfqueryparam cfsqltype="CF_SQL_INTEGER" value="#arguments.pgid#">
                AND l.linkloc_tb in ('t','i')
            ORDER BY
                l.link_no
        </cfquery>
<cfcatch type="any">
    <cfif NOT isCacheInfrastructureFailure(cfcatch)>
        <cfrethrow>
    </cfif>
    <cfset logCacheFallback("GetPageAppLinks", arguments.pgid, cfcatch)>
<cfquery result="result" name="FindLinksT">
            SELECT
                l.linkid,
                l.linkurl,
                l.linkname,
                l.linktype,
                l.link_no,
                l.linkloc_tb,
                l.pluginname,
                l.rel,
                l.hrefid
            FROM
                pgapplinks l
                INNER JOIN pgplugins p ON p.pluginName = l.pluginname
                INNER JOIN pgpagespluginsxref x ON x.pluginid = p.pluginid
                INNER JOIN pgpages g ON g.pgid = x.pgid
            WHERE
                g.pgid = <cfqueryparam cfsqltype="CF_SQL_INTEGER" value="#arguments.pgid#">
                AND l.linkloc_tb in ('t','i')
            ORDER BY
                l.link_no
        </cfquery>
</cfcatch>
</cftry>
<cfif structKeyExists(request,"perfSvcQueryCount")><cfset request.perfSvcQueryCount++></cfif>

<cfreturn FindLinksT>
    </cffunction>

<cffunction output="false" name="GetLinksForPageB" access="public" returntype="query" >
        <cfargument name="pgid" type="numeric" required="true">

<cfset var result = "">

<cftry>
<!--- PERF: Page layout links rarely change; cache for 30 minutes. --->
<cfquery name="result" cachedwithin="#createTimeSpan(0,0,30,0)#">
            SELECT
                l.linkid, l.linkurl, l.linkname, l.linktype,
                l.link_no, l.linkloc_tb, l.pluginname,
                l.rel, l.hrefid
            FROM pgapplinks l
            INNER JOIN pgplugins p ON p.pluginName = l.pluginname
            INNER JOIN pgpagespluginsxref x ON x.pluginid = p.pluginid
            INNER JOIN pgpages g ON g.pgid = x.pgid
            WHERE g.pgid = <cfqueryparam cfsqltype="CF_SQL_INTEGER" value="#arguments.pgid#">
              AND l.linkloc_tb = 'b'
              AND l.linkname NOT LIKE '%calendar - custom%'
              AND l.linktype <> 'css'
            ORDER BY l.link_no
        </cfquery>
<cfcatch type="any">
    <cfif NOT isCacheInfrastructureFailure(cfcatch)>
        <cfrethrow>
    </cfif>
    <cfset logCacheFallback("GetLinksForPageB", arguments.pgid, cfcatch)>
<cfquery name="result">
            SELECT
                l.linkid, l.linkurl, l.linkname, l.linktype,
                l.link_no, l.linkloc_tb, l.pluginname,
                l.rel, l.hrefid
            FROM pgapplinks l
            INNER JOIN pgplugins p ON p.pluginName = l.pluginname
            INNER JOIN pgpagespluginsxref x ON x.pluginid = p.pluginid
            INNER JOIN pgpages g ON g.pgid = x.pgid
            WHERE g.pgid = <cfqueryparam cfsqltype="CF_SQL_INTEGER" value="#arguments.pgid#">
              AND l.linkloc_tb = 'b'
              AND l.linkname NOT LIKE '%calendar - custom%'
              AND l.linktype <> 'css'
            ORDER BY l.link_no
        </cfquery>
</cfcatch>
</cftry>
<cfif structKeyExists(request,"perfSvcQueryCount")><cfset request.perfSvcQueryCount++></cfif>

<cfreturn result>
    </cffunction>

<!---
    True only when the exception type is a class from a ColdFusion cache engine
    (JCS, ehcache) or ColdFusion's own cache package. A raw Java exception thrown through
    cfquery reports its class name as cfcatch.type; ERR-35A07476 was
    org.apache.commons.jcs.access.exception.CacheException. Database errors report
    type "Database" and are never matched. Never throws.
--->
<cffunction output="false" name="isCacheInfrastructureFailure" access="private" returntype="boolean">
        <cfargument name="exception" type="any" required="true">

<cfset var typeName = "">

<cftry>
    <cfset typeName = toString(arguments.exception.type)>
    <cfcatch type="any">
        <cfreturn false>
    </cfcatch>
</cftry>

<cfreturn reFindNoCase("^(org\.apache\.commons\.jcs\.|net\.sf\.ehcache\.|coldfusion\.cache\.)", typeName) GT 0>
    </cffunction>

<!--- Records the original caching failure. A logging problem must not break the page. --->
<cffunction output="false" name="logCacheFallback" access="private" returntype="void">
        <cfargument name="functionName" type="string" required="true">
        <cfargument name="pgid" type="numeric" required="true">
        <cfargument name="exception" type="any" required="true">

<cfset var msg = "">

<cftry>
    <cfset msg = "PageAppLinks." & arguments.functionName & " pgid=" & arguments.pgid
                 & " query cache unavailable, ran uncached once. type=" & toString(arguments.exception.type)
                 & " message=" & left(toString(arguments.exception.message), 500)>
    <cflog file="TAO_cache_fallback" type="warning" text="#msg#">
    <cfcatch type="any">
    </cfcatch>
</cftry>
    </cffunction>

</cfcomponent>

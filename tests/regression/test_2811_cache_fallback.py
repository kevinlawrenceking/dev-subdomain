"""#2811 (ERR-35A07476): uncached fallback in PageAppLinks + explicit datasource on SELpgcomps.

Static checks only. The cache failure itself (ColdFusion unable to read /cache.ccf) cannot be
reproduced outside the ColdFusion server.
"""
import re
import unittest

from _tao import cf_function, cfqueries, src, strip_cf_comments, unparameterized_hashes

SVC = "services/PageAppLinks.cfc"
DS_ATTR = ("datasource=\"#(structKeyExists(request, 'dsn') AND len(request.dsn)) "
           "? request.dsn : application.dsn#\"")
PUBLIC = ("GetPageAppLinks", "GetLinksForPageB")
# Mirror of the pattern in isCacheInfrastructureFailure.
CACHE_TYPE = r"^(org\.apache\.commons\.jcs\.|net\.sf\.ehcache\.|coldfusion\.cache\.)"


def norm(sql):
    return re.sub(r"\s+", " ", sql).strip()


def body(fn):
    return strip_cf_comments(cf_function(src(SVC), fn))


class FallbackStructure(unittest.TestCase):
    def test_each_function_has_one_cached_and_one_uncached_copy(self):
        for fn in PUBLIC:
            with self.subTest(function=fn):
                qs = list(cfqueries(body(fn)))
                self.assertEqual(len(qs), 2)
                cached, uncached = qs
                self.assertIn('cachedwithin="#createTimeSpan(0,0,30,0)#"', cached[0])
                self.assertNotIn("cachedwithin", uncached[0].lower())
                self.assertNotIn("cachedafter", uncached[0].lower())

    def test_uncached_copy_runs_identical_sql_and_parameters(self):
        for fn in PUBLIC:
            with self.subTest(function=fn):
                cached, uncached = list(cfqueries(body(fn)))
                self.assertEqual(norm(cached[1]), norm(uncached[1]))
                self.assertEqual(cached[1].count("<cfqueryparam"), 1)
                self.assertIn('cfsqltype="CF_SQL_INTEGER" value="#arguments.pgid#"', uncached[1])
                self.assertEqual(unparameterized_hashes(uncached[1]), [])

    def test_query_name_result_and_datasource_selection_unchanged(self):
        top_cached, top_uncached = list(cfqueries(body("GetPageAppLinks")))
        self.assertEqual(norm(top_uncached[0]), 'result="result" name="FindLinksT"')
        self.assertEqual(norm(top_cached[0]).replace(' cachedwithin="#createTimeSpan(0,0,30,0)#"', ""),
                         norm(top_uncached[0]))
        b_cached, b_uncached = list(cfqueries(body("GetLinksForPageB")))
        self.assertEqual(norm(b_uncached[0]), 'name="result"')
        # Neither copy names a datasource: both keep using the application default, as before.
        for attrs in (top_cached[0], top_uncached[0], b_cached[0], b_uncached[0]):
            self.assertNotIn("datasource", attrs.lower())
        self.assertIn("<cfreturn FindLinksT>", body("GetPageAppLinks"))
        self.assertIn("<cfreturn result>", body("GetLinksForPageB"))

    def test_fallback_is_reached_only_through_the_guard(self):
        for fn in PUBLIC:
            with self.subTest(function=fn):
                b = body(fn)
                self.assertEqual(b.count("<cftry>"), 1)
                self.assertEqual(b.count("<cfcatch"), 1)
                catch = b[b.index("<cfcatch"):b.index("</cfcatch>")]
                guard = catch.index("<cfif NOT isCacheInfrastructureFailure(cfcatch)>")
                rethrow = catch.index("<cfrethrow>")
                log = catch.index('logCacheFallback("%s", arguments.pgid, cfcatch)' % fn)
                query = catch.index("<cfquery")
                self.assertTrue(guard < rethrow < log < query)
                # Exactly one uncached attempt, and it is not itself wrapped: a failure propagates.
                self.assertEqual(len(re.findall(r"<cfquery[\s>]", catch)), 1)
                self.assertNotIn("<cftry", catch)

    def test_no_retry_loop(self):
        text = strip_cf_comments(src(SVC)).lower()
        for token in ("<cfloop", "<cfwhile", "while (", "for (", "sleep(", "<cfthread"):
            self.assertNotIn(token, text)

    def test_query_variables_are_function_local(self):
        self.assertIn('<cfset var FindLinksT = "">', body("GetPageAppLinks"))
        for fn in PUBLIC:
            self.assertIn('<cfset var result = "">', body(fn))


class CacheFailureDetection(unittest.TestCase):
    def test_pattern_in_source_matches_the_mirror(self):
        b = body("isCacheInfrastructureFailure")
        self.assertIn('reFindNoCase("%s", typeName) GT 0' % CACHE_TYPE, b)
        self.assertIn("arguments.exception.type", b)
        # Decision is made on the exception type only, never on message text.
        self.assertNotIn(".message", b)
        self.assertIn("<cfreturn false>", b)

    def test_recorded_exception_and_cache_engines_match(self):
        for t in ("org.apache.commons.jcs.access.exception.CacheException",  # ERR-35A07476
                  "org.apache.commons.jcs.access.exception.ConfigurationException",
                  "net.sf.ehcache.CacheException",
                  "coldfusion.cache.CacheExceptions$CacheInitializationException"):
            with self.subTest(type=t):
                self.assertIsNotNone(re.search(CACHE_TYPE, t, re.I))

    def test_database_and_other_exceptions_do_not_match(self):
        for t in ("Database", "Expression", "Application", "Any", "",
                  "java.sql.SQLException", "java.lang.NullPointerException",
                  "coldfusion.tagext.sql.QueryTag$InvalidTagAttributeException",
                  "coldfusion.sql.DatabaseException",
                  "com.mysql.cj.jdbc.exceptions.CommunicationsException",
                  "my.org.apache.commons.jcs.Fake"):
            with self.subTest(type=t):
                self.assertIsNone(re.search(CACHE_TYPE, t, re.I))


class FailureIsLogged(unittest.TestCase):
    def test_log_records_original_type_and_message(self):
        b = body("logCacheFallback")
        self.assertIn('<cflog file="TAO_cache_fallback" type="warning" text="#msg#">', b)
        self.assertIn("toString(arguments.exception.type)", b)
        self.assertIn("left(toString(arguments.exception.message), 500)", b)
        self.assertIn("arguments.functionName", b)
        self.assertIn("arguments.pgid", b)

    def test_logging_cannot_break_the_page(self):
        b = body("logCacheFallback")
        self.assertTrue(b.index("<cftry>") < b.index("<cflog") < b.index("<cfcatch"))


class SelPgCompsDatasource(unittest.TestCase):
    def test_selpgcomps_carries_the_request_datasource(self):
        b = cf_function(src("services/ComponentService.cfc"), "SELpgcomps")
        tags = re.findall(r"<cfquery(\s[^>]*)>", b, flags=re.I)
        self.assertEqual(len(tags), 1)
        self.assertIn(DS_ATTR, tags[0])
        self.assertIn("FROM pgcomps c", b)
        self.assertIn("compOwner = 'U' and c.appid <> 3", b)


if __name__ == "__main__":
    unittest.main()

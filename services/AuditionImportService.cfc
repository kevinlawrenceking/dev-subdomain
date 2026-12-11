/**
 * AuditionImportService.cfc
 *
 * Core service for Audition Import operations.
 * Handles job management, ownership verification, locking, status transitions, and event logging.
 * Direct port of ContactImportV3Service.cfc with audition-domain table references.
 *
 * All public methods return stable response envelopes:
 *   Success: {success: true, message: "", data: {...}}
 *   Failure: {success: false, code: "ERROR_CODE", message: "...", data: {...}}
 *
 * CRITICAL: All SQL queries enforce ownership via WHERE clauses (not post-query IF checks).
 * CRITICAL: All queries use cfqueryparam - no string concatenation.
 *
 * @author TAO Development
 * @created 2026-03-09
 */
component displayname="AuditionImportService" accessors="true" output="false" {

    // =============================================================
    // VALID STATUS VALUES AND TRANSITIONS
    // =============================================================

    variables.VALID_STATUSES = [
        "created",
        "uploaded",
        "parsing",
        "parsed",
        "mapping",
        "reviewing",
        "finalizing",
        "completed",
        "failed",
        "cancelled"
    ];

    variables.STATUS_TRANSITIONS = {
        "created": ["uploaded", "failed", "cancelled"],
        "uploaded": ["parsing", "failed", "cancelled"],
        "parsing": ["parsed", "failed", "cancelled"],
        "parsed": ["mapping", "reviewing", "failed", "cancelled"],
        "mapping": ["reviewing", "failed", "cancelled"],
        "reviewing": ["finalizing", "failed", "cancelled"],
        "finalizing": ["completed", "failed", "cancelled", "reviewing"],
        "completed": ["reviewing"],
        "failed": ["reviewing"],
        "cancelled": ["reviewing"]
    };

    // =============================================================
    // CONSTRUCTOR
    // =============================================================

    public AuditionImportService function init() {
        return this;
    }

    // =============================================================
    // JSON ENVELOPE HELPERS
    // =============================================================

    public struct function ok(struct data = {}, string message = "") {
        return {
            "success": true,
            "message": arguments.message,
            "data": arguments.data
        };
    }

    public struct function fail(required string code, required string message, struct data = {}) {
        return {
            "success": false,
            "code": arguments.code,
            "message": arguments.message,
            "data": arguments.data
        };
    }

    // =============================================================
    // FEATURE FLAG HELPERS
    // =============================================================

    /**
     * Check if Audition Import is enabled for a specific user.
     */
    public boolean function isAuditionImportEnabled(required numeric userid) {
        try {
            if (!structKeyExists(application, "features")) {
                return false;
            }
            if (structKeyExists(application.features, "auditionImportEnabled")
                && application.features.auditionImportEnabled eq true) {
                return true;
            }
            if (structKeyExists(application.features, "auditionImportAllowedUsers")
                && isArray(application.features.auditionImportAllowedUsers)
                && arrayFind(application.features.auditionImportAllowedUsers, arguments.userid) gt 0) {
                return true;
            }
            return false;
        } catch (any e) {
            return false;
        }
    }

    /**
     * Get current feature flag status for diagnostics.
     */
    public struct function getFeatureFlagStatus() {
        var status = {
            "auditionImportEnabled": false,
            "allowedUserCount": 0,
            "allowedUserIds": [],
            "cacheAge": 0,
            "cacheTTL": 60
        };
        try {
            if (structKeyExists(application, "features")) {
                if (structKeyExists(application.features, "auditionImportEnabled")) {
                    status.auditionImportEnabled = application.features.auditionImportEnabled;
                }
                if (structKeyExists(application.features, "auditionImportAllowedUsers")) {
                    status.allowedUserIds = application.features.auditionImportAllowedUsers;
                    status.allowedUserCount = arrayLen(application.features.auditionImportAllowedUsers);
                }
            }
            if (structKeyExists(application, "featureFlagCacheTime")) {
                status.cacheAge = dateDiff("s", application.featureFlagCacheTime, now());
            }
            if (structKeyExists(application, "featureFlagCacheTTL")) {
                status.cacheTTL = application.featureFlagCacheTTL;
            }
        } catch (any e) {
            // Ignore errors, return defaults
        }
        return status;
    }

    // =============================================================
    // JOB HELPERS
    // =============================================================

    private struct function getJob(required numeric job_id) {
        var result = {
            "found": false
        };

        try {
            var qJob = queryExecute(
                "SELECT
                    job_id, userid, source_filename, file_type, file_size, file_hash,
                    stored_file_path, status, error_message,
                    created_at, updated_at, started_at, finished_at,
                    total_rows, parsed_rows, valid_rows, problem_rows,
                    dupe_rows, imported_rows, skipped_rows,
                    options_json, import_mode
                FROM import_auditions_jobs
                WHERE job_id = :job_id",
                { job_id: { value: arguments.job_id, cfsqltype: "cf_sql_integer" } },
                { datasource: application.datasource }
            );
            if (structKeyExists(request, "perfSvcQueryCount")) request.perfSvcQueryCount++;

            if (qJob.recordCount eq 1) {
                result.found = true;
                result.job = queryGetRow(qJob, 1);
            }
        } catch (any e) {
            result.found = false;
            result.error = e.message;
            result.errorType = e.type;
            try {
                writeLog(text="[AuditionImport] getJob FAIL job_id=#arguments.job_id# error=#e.message# detail=#e.detail# type=#e.type#", file="import_auditions", type="error");
            } catch (any logErr) {}
        }

        return result;
    }

    public struct function assertJobOwnership(required numeric job_id, required numeric userid) {
        try {
            var qCheck = queryExecute(
                "SELECT job_id
                FROM import_auditions_jobs
                WHERE job_id = :job_id
                  AND userid = :userid",
                {
                    job_id: { value: arguments.job_id, cfsqltype: "cf_sql_integer" },
                    userid: { value: arguments.userid, cfsqltype: "cf_sql_integer" }
                },
                { datasource: application.datasource }
            );
            if (structKeyExists(request, "perfSvcQueryCount")) request.perfSvcQueryCount++;

            if (qCheck.recordCount eq 1) {
                return { "valid": true };
            } else {
                return fail(
                    code = "ACCESS_DENIED",
                    message = "You do not have access to this import job.",
                    data = { job_id: arguments.job_id }
                );
            }
        } catch (any e) {
            try {
                writeLog(text="[AuditionImport] assertJobOwnership FAIL job_id=#arguments.job_id# userid=#arguments.userid# error=#e.message#", file="import_auditions", type="error");
            } catch (any logErr) {}
            return fail(
                code = "OWNERSHIP_CHECK_ERROR",
                message = "Unable to verify job ownership.",
                data = { job_id: arguments.job_id }
            );
        }
    }

    public struct function getJobForUser(required numeric job_id, required numeric userid) {
        try {
            var qJob = queryExecute(
                "SELECT job_id, userid, source_filename, file_type, file_size, file_hash,
                    stored_file_path, status, error_message, created_at, updated_at,
                    started_at, finished_at, total_rows, parsed_rows, valid_rows,
                    problem_rows, dupe_rows, imported_rows, skipped_rows,
                    options_json, import_mode
                FROM import_auditions_jobs WHERE job_id = :job_id AND userid = :userid",
                {
                    job_id: { value: arguments.job_id, cfsqltype: "cf_sql_integer" },
                    userid: { value: arguments.userid, cfsqltype: "cf_sql_integer" }
                },
                { datasource: application.datasource }
            );
            if (structKeyExists(request, "perfSvcQueryCount")) request.perfSvcQueryCount++;

            if (qJob.recordCount eq 0) {
                var qExists = queryExecute(
                    "SELECT job_id FROM import_auditions_jobs WHERE job_id = :job_id",
                    { job_id: { value: arguments.job_id, cfsqltype: "cf_sql_integer" } },
                    { datasource: application.datasource }
                );
                if (structKeyExists(request, "perfSvcQueryCount")) request.perfSvcQueryCount++;

                if (qExists.recordCount eq 0) {
                    return fail(code = "NOT_FOUND", message = "Import job not found.", data = { job_id: arguments.job_id });
                } else {
                    return fail(code = "ACCESS_DENIED", message = "You do not have access to this import job.", data = { job_id: arguments.job_id });
                }
            }

            return ok(data = { "job": queryGetRow(qJob, 1) }, message = "");

        } catch (any e) {
            try {
                logEvent(job_id = arguments.job_id, userid = arguments.userid, event_type = "error_get_job", detail = { error: e.message, detail: e.detail });
            } catch (any logErr) {}
            try {
                writeLog(text="[AuditionImport] getJobForUser FAIL job_id=#arguments.job_id# userid=#arguments.userid# error=#e.message#", file="import_auditions", type="error");
            } catch (any wlErr) {}
            return fail(code = "INTERNAL_ERROR", message = "An error occurred loading this job. Check server logs for details.", data = { job_id: arguments.job_id, error_type: e.type });
        }
    }

    // =============================================================
    // EVENT LOGGING
    // =============================================================

    public boolean function logEvent(
        required numeric job_id,
        required numeric userid,
        required string event_type,
        struct detail = {},
        numeric row_id = 0,
        string correlation_id = ""
    ) {
        try {
            var detailJson = "";
            if (!structIsEmpty(arguments.detail)) {
                if (len(arguments.correlation_id)) {
                    arguments.detail["correlation_id"] = arguments.correlation_id;
                }
                detailJson = serializeJSON(arguments.detail);
            }

            if (arguments.row_id gt 0) {
                queryExecute(
                    "INSERT INTO import_auditions_events (job_id, userid, event_type, event_detail, row_id, created_at)
                    VALUES (:job_id, :userid, :event_type, :event_detail, :row_id, NOW())",
                    {
                        job_id: { value: arguments.job_id, cfsqltype: "cf_sql_integer" },
                        userid: { value: arguments.userid, cfsqltype: "cf_sql_integer" },
                        event_type: { value: arguments.event_type, cfsqltype: "cf_sql_varchar", maxlength: 50 },
                        event_detail: { value: detailJson, cfsqltype: "cf_sql_longvarchar", null: !len(detailJson) },
                        row_id: { value: arguments.row_id, cfsqltype: "cf_sql_integer" }
                    },
                    { datasource: application.datasource }
                );
                if (structKeyExists(request, "perfSvcQueryCount")) request.perfSvcQueryCount++;
            } else {
                queryExecute(
                    "INSERT INTO import_auditions_events (job_id, userid, event_type, event_detail, created_at)
                    VALUES (:job_id, :userid, :event_type, :event_detail, NOW())",
                    {
                        job_id: { value: arguments.job_id, cfsqltype: "cf_sql_integer" },
                        userid: { value: arguments.userid, cfsqltype: "cf_sql_integer" },
                        event_type: { value: arguments.event_type, cfsqltype: "cf_sql_varchar", maxlength: 50 },
                        event_detail: { value: detailJson, cfsqltype: "cf_sql_longvarchar", null: !len(detailJson) }
                    },
                    { datasource: application.datasource }
                );
                if (structKeyExists(request, "perfSvcQueryCount")) request.perfSvcQueryCount++;
            }
            return true;
        } catch (any e) {
            try {
                writeLog(text="[AuditionImport] logEvent FAIL job_id=#arguments.job_id# event_type=#arguments.event_type# error=#e.message#", file="import_auditions", type="error");
            } catch (any wlErr) {}
            return false;
        }
    }

    // ============================================================
    // LOCKING - Uses status transitions as lock mechanism
    // ============================================================

    public struct function acquireJobLock(
        required numeric job_id,
        required numeric userid,
        required string lock_token,
        required string lock_purpose
    ) {
        try {
            var targetStatus = "";
            var validSourceStatuses = [];

            switch (arguments.lock_purpose) {
                case "finalize":
                    targetStatus = "finalizing";
                    validSourceStatuses = ["reviewing", "finalizing"];
                    break;
                case "parse":
                    targetStatus = "parsing";
                    validSourceStatuses = ["uploaded"];
                    break;
                default:
                    return { "acquired": false, "message": "Unknown lock purpose: " & arguments.lock_purpose };
            }

            var statusListValue = arrayToList(validSourceStatuses, ",");

            var qResult = {};
            queryExecute(
                "UPDATE import_auditions_jobs SET status = :target_status, updated_at = NOW()
                 WHERE job_id = :job_id AND userid = :userid AND status IN (:status_list)",
                {
                    job_id: { value: arguments.job_id, cfsqltype: "cf_sql_integer" },
                    userid: { value: arguments.userid, cfsqltype: "cf_sql_integer" },
                    target_status: { value: targetStatus, cfsqltype: "cf_sql_varchar", maxlength: 20 },
                    status_list: { value: statusListValue, cfsqltype: "cf_sql_varchar", list: true }
                },
                { datasource: application.datasource, result: "qResult" }
            );
            if (structKeyExists(request, "perfSvcQueryCount")) request.perfSvcQueryCount++;

            if (qResult.recordCount eq 1) {
                logEvent(job_id = arguments.job_id, userid = arguments.userid, event_type = "lock_acquired", detail = { purpose: arguments.lock_purpose });
                writeLog(file="import_auditions", text="[acquireJobLock] ACQUIRED job_id=" & arguments.job_id & " userid=" & arguments.userid & " purpose=" & arguments.lock_purpose);
                return { "acquired": true, "message": "" };
            } else {
                var jobResult = getJobForUser(arguments.job_id, arguments.userid);
                if (!jobResult.success) {
                    return { "acquired": false, "message": jobResult.message };
                }
                writeLog(file="import_auditions", text="[acquireJobLock] DENIED job_id=" & arguments.job_id & " userid=" & arguments.userid & " purpose=" & arguments.lock_purpose & " current_status=" & jobResult.data.job.status);
                return { "acquired": false, "message": "Job cannot be locked from current status: " & jobResult.data.job.status };
            }
        } catch (any e) {
            logEvent(job_id = arguments.job_id, userid = arguments.userid, event_type = "lock_error", detail = { error: e.message });
            writeLog(file="import_auditions", text="[acquireJobLock] ERROR job_id=" & arguments.job_id & " userid=" & arguments.userid & " message=" & e.message);
            return { "acquired": false, "message": "Lock acquisition failed: " & e.message };
        }
    }

    public struct function releaseJobLock(
        required numeric job_id,
        required numeric userid,
        required string lock_token
    ) {
        try {
            var jobResult = getJobForUser(arguments.job_id, arguments.userid);
            if (!jobResult.success) {
                return { "released": false, "message": jobResult.message };
            }

            var job = jobResult.data.job;
            var targetStatus = "";
            switch (job.status) {
                case "finalizing": targetStatus = "reviewing"; break;
                case "parsing": targetStatus = "uploaded"; break;
                default:
                    return { "released": false, "message": "Job is not currently locked. Status: " & job.status };
            }

            queryExecute(
                "UPDATE import_auditions_jobs SET status = :target_status, updated_at = NOW() WHERE job_id = :job_id AND userid = :userid",
                {
                    job_id: { value: arguments.job_id, cfsqltype: "cf_sql_integer" },
                    userid: { value: arguments.userid, cfsqltype: "cf_sql_integer" },
                    target_status: { value: targetStatus, cfsqltype: "cf_sql_varchar", maxlength: 20 }
                },
                { datasource: application.datasource }
            );
            if (structKeyExists(request, "perfSvcQueryCount")) request.perfSvcQueryCount++;

            logEvent(job_id = arguments.job_id, userid = arguments.userid, event_type = "lock_released", detail = { previous_status: job.status, new_status: targetStatus });
            writeLog(file="import_auditions", text="[releaseJobLock] RELEASED job_id=" & arguments.job_id & " from=" & job.status & " to=" & targetStatus);
            return { "released": true };
        } catch (any e) {
            logEvent(job_id = arguments.job_id, userid = arguments.userid, event_type = "lock_release_error", detail = { error: e.message });
            writeLog(file="import_auditions", text="[releaseJobLock] ERROR job_id=" & arguments.job_id & " message=" & e.message);
            return { "released": false, "message": "Lock release failed: " & e.message };
        }
    }

    // ============================================================
    // STATUS TRANSITIONS
    // ============================================================

    public struct function setJobStatus(
        required numeric job_id,
        required numeric userid,
        required string new_status,
        string error_message = ""
    ) {
        try {
            writeLog(file="import_auditions", text="[service] setJobStatus START job_id=" & arguments.job_id & " userid=" & arguments.userid & " new_status=" & arguments.new_status);
            if (!arrayFindNoCase(variables.VALID_STATUSES, arguments.new_status)) {
                return fail(code = "INVALID_STATUS", message = "Invalid status: " & arguments.new_status, data = { valid_statuses: variables.VALID_STATUSES });
            }

            if (arguments.new_status eq "failed" && !len(trim(arguments.error_message))) {
                return fail(code = "MISSING_ERROR_MESSAGE", message = "Error message required for failed status.", data = {});
            }

            var jobResult = getJobForUser(arguments.job_id, arguments.userid);
            if (!jobResult.success) { return jobResult; }

            var currentStatus = jobResult.data.job.status;

            if (!isValidTransition(currentStatus, arguments.new_status)) {
                return fail(code = "INVALID_STATE", message = "Cannot transition from " & currentStatus & " to " & arguments.new_status, data = { current_status: currentStatus, allowed: structKeyExists(variables.STATUS_TRANSITIONS, currentStatus) ? variables.STATUS_TRANSITIONS[currentStatus] : [] });
            }

            var additionalFields = "";
            var additionalParams = {};

            if (arguments.new_status eq "parsing" || arguments.new_status eq "finalizing") {
                additionalFields = ", started_at = NOW()";
            }
            if (arguments.new_status eq "completed" || arguments.new_status eq "failed" || arguments.new_status eq "cancelled") {
                additionalFields = ", finished_at = NOW()";
            }
            if (arguments.new_status eq "failed" && len(arguments.error_message)) {
                additionalFields = additionalFields & ", error_message = :error_message";
                additionalParams.error_message = { value: arguments.error_message, cfsqltype: "cf_sql_longvarchar" };
            }

            var params = {
                job_id: { value: arguments.job_id, cfsqltype: "cf_sql_integer" },
                userid: { value: arguments.userid, cfsqltype: "cf_sql_integer" },
                new_status: { value: arguments.new_status, cfsqltype: "cf_sql_varchar", maxlength: 20 }
            };
            structAppend(params, additionalParams);

            queryExecute("UPDATE import_auditions_jobs SET status = :new_status, updated_at = NOW() " & additionalFields & " WHERE job_id = :job_id AND userid = :userid", params, { datasource: application.datasource });
            if (structKeyExists(request, "perfSvcQueryCount")) request.perfSvcQueryCount++;

            logEvent(job_id = arguments.job_id, userid = arguments.userid, event_type = "status_changed", detail = { from_status: currentStatus, to_status: arguments.new_status });
            writeLog(file="import_auditions", text="[setJobStatus] TRANSITION job_id=" & arguments.job_id & " from=" & currentStatus & " to=" & arguments.new_status);

            return ok(data = { previous_status: currentStatus, new_status: arguments.new_status }, message = "Status updated.");
        } catch (any e) {
            logEvent(job_id = arguments.job_id, userid = arguments.userid, event_type = "status_change_error", detail = { error: e.message });
            writeLog(file="import_auditions", text="[service.setJobStatus] ERROR job_id=" & arguments.job_id & " new_status=" & arguments.new_status & " message=" & e.message);
            return fail(code = "INTERNAL_ERROR", message = "Status update failed.", data = { job_id: arguments.job_id });
        }
    }

    private boolean function isValidTransition(required string from_status, required string to_status) {
        if (arguments.from_status eq arguments.to_status) { return true; }
        if (!structKeyExists(variables.STATUS_TRANSITIONS, arguments.from_status)) { return false; }
        return arrayFindNoCase(variables.STATUS_TRANSITIONS[arguments.from_status], arguments.to_status) > 0;
    }

    // ============================================================
    // ROW QUERY METHODS
    // ============================================================

    public struct function getJobStats(required numeric job_id) {
        var stats = {
            "total": 0,
            "ready": 0,
            "problem": 0,
            "dupe": 0,
            "ignored": 0,
            "imported": 0
        };

        try {
            var qStats = queryExecute(
                "SELECT status, COUNT(*) as cnt
                 FROM import_auditions_rows
                 WHERE job_id = :job_id
                 GROUP BY status",
                { job_id: { value: arguments.job_id, cfsqltype: "cf_sql_integer" } },
                { datasource: application.datasource }
            );
            if (structKeyExists(request, "perfSvcQueryCount")) request.perfSvcQueryCount++;

            var total = 0;
            for (var row in qStats) {
                var st = lcase(row.status);
                total += row.cnt;
                if (structKeyExists(stats, st)) {
                    stats[st] = row.cnt;
                } else if (st eq "failed") {
                    stats.imported += row.cnt;
                }
            }
            stats.total = total;

        } catch (any e) {
            writeLog(file="import_auditions", text="[getJobStats] ERROR job_id=" & arguments.job_id & " msg=" & e.message & " detail=" & e.detail, type="error");
        }

        return stats;
    }

    public struct function getRows(
        required numeric job_id,
        required numeric userid,
        string statusFilter = "all",
        numeric page = 1,
        numeric pageSize = 50,
        string search = ""
    ) {
        try {
            var safePage = max(1, arguments.page);
            var safePageSize = min(200, max(1, arguments.pageSize));
            var offset = (safePage - 1) * safePageSize;

            var searchTerm = trim(arguments.search);
            var hasSearch = len(searchTerm) gt 0;

            // Build status filter clause
            var statusClause = "";
            if (arguments.statusFilter neq "all" and len(arguments.statusFilter)) {
                if (arguments.statusFilter eq "imported") {
                    statusClause = "AND r.status IN ('imported','failed')";
                } else {
                    statusClause = "AND r.status = :status";
                }
            }

            // Build search clause: search across audition-specific fields
            var searchClause = "";
            if (hasSearch) {
                searchClause = "AND r.row_id IN (
                    SELECT DISTINCT f.row_id FROM import_auditions_facts f
                    WHERE f.row_id IN (SELECT r2.row_id FROM import_auditions_rows r2 WHERE r2.job_id = :job_id_search)
                      AND f.field_name IN ('contact_name','project_name','role_name','casting_director')
                      AND f.normalized_value LIKE :search_term
                )";
            }

            // Get total count (ownership enforced via JOIN to jobs table)
            var countSql = "SELECT COUNT(*) as cnt FROM import_auditions_rows r
                INNER JOIN import_auditions_jobs j ON j.job_id = r.job_id AND j.userid = :userid
                WHERE r.job_id = :job_id #statusClause# #searchClause#";
            var countParams = {
                job_id: { value: arguments.job_id, cfsqltype: "cf_sql_integer" },
                userid: { value: arguments.userid, cfsqltype: "cf_sql_integer" }
            };
            if (len(statusClause) and arguments.statusFilter neq "imported") {
                countParams.status = { value: arguments.statusFilter, cfsqltype: "cf_sql_varchar" };
            }
            if (hasSearch) {
                countParams.job_id_search = { value: arguments.job_id, cfsqltype: "cf_sql_integer" };
                countParams.search_term = { value: "%" & searchTerm & "%", cfsqltype: "cf_sql_varchar" };
            }

            var qCount = queryExecute(countSql, countParams, { datasource: application.datasource });
            if (structKeyExists(request, "perfSvcQueryCount")) request.perfSvcQueryCount++;
            var totalRows = qCount.cnt;
            var totalPages = ceiling(totalRows / safePageSize);

            // Fetch rows (ownership enforced via JOIN to jobs table)
            var rowsSql = "
                SELECT r.row_id, r.row_num, r.status, r.error_count, r.warning_count,
                       r.matched_audition_id, r.best_match_score, r.user_action,
                       r.created_audition_id, r.import_error,
                       r.validation_summary, r.dupe_candidates_json
                FROM import_auditions_rows r
                INNER JOIN import_auditions_jobs j ON j.job_id = r.job_id AND j.userid = :userid
                WHERE r.job_id = :job_id
                #statusClause#
                #searchClause#
                ORDER BY r.row_num ASC
                LIMIT :limit OFFSET :offset
            ";

            var rowParams = {
                job_id: { value: arguments.job_id, cfsqltype: "cf_sql_integer" },
                userid: { value: arguments.userid, cfsqltype: "cf_sql_integer" },
                limit: { value: safePageSize, cfsqltype: "cf_sql_integer" },
                offset: { value: offset, cfsqltype: "cf_sql_integer" }
            };
            if (len(statusClause) and arguments.statusFilter neq "imported") {
                rowParams.status = { value: arguments.statusFilter, cfsqltype: "cf_sql_varchar" };
            }
            if (hasSearch) {
                rowParams.job_id_search = { value: arguments.job_id, cfsqltype: "cf_sql_integer" };
                rowParams.search_term = { value: "%" & searchTerm & "%", cfsqltype: "cf_sql_varchar" };
            }

            var qRows = queryExecute(rowsSql, rowParams, { datasource: application.datasource });
            if (structKeyExists(request, "perfSvcQueryCount")) request.perfSvcQueryCount++;

            // Collect row IDs for batch fact loading
            var rowIds = [];
            for (var row in qRows) {
                arrayAppend(rowIds, row.row_id);
            }

            // Batch load facts
            var factsMap = {};
            if (arrayLen(rowIds) gt 0) {
                var qFacts = queryExecute(
                    "SELECT f.row_id, f.field_name, f.normalized_value, f.is_valid,
                            f.validation_code, f.validation_message
                     FROM import_auditions_facts f
                     WHERE f.row_id IN (:row_id_list)
                     ORDER BY f.row_id, f.field_name",
                    { row_id_list: { value: arrayToList(rowIds), cfsqltype: "cf_sql_integer", list: true } },
                    { datasource: application.datasource }
                );
                if (structKeyExists(request, "perfSvcQueryCount")) request.perfSvcQueryCount++;

                for (var fact in qFacts) {
                    if (!structKeyExists(factsMap, fact.row_id)) {
                        factsMap[fact.row_id] = { data: {}, validation: {}, errors: [] };
                    }
                    factsMap[fact.row_id].data[fact.field_name] = isNull(fact.normalized_value) ? "" : fact.normalized_value;
                    factsMap[fact.row_id].validation[fact.field_name] = fact.is_valid ? true : false;
                    if (!fact.is_valid and len(fact.validation_message)) {
                        arrayAppend(factsMap[fact.row_id].errors, {
                            "field": fact.field_name,
                            "code": isNull(fact.validation_code) ? "" : fact.validation_code,
                            "message": fact.validation_message
                        });
                    }
                }
            }

            // Build rows array
            var rows = [];
            for (var row in qRows) {

                // Merge row-level errors from validation_summary into factsMap
                // so they display alongside fact-level errors in the UI.
                // Row-level errors catch required-field-missing and unmapped-column cases.
                if (!isNull(row.validation_summary) and len(row.validation_summary)) {
                    try {
                        var vs = deserializeJSON(row.validation_summary);
                        if (structKeyExists(vs, "errors") and isArray(vs.errors) and arrayLen(vs.errors)) {
                            if (!structKeyExists(factsMap, row.row_id)) {
                                factsMap[row.row_id] = { data: {}, validation: {}, errors: [] };
                            }
                            // Track which fields already have fact-level errors
                            var coveredFields = {};
                            for (var fe in factsMap[row.row_id].errors) {
                                coveredFields[fe.field] = true;
                            }
                            for (var rowErr in vs.errors) {
                                var ef = structKeyExists(rowErr, "field") ? rowErr.field : (structKeyExists(rowErr, "FIELD") ? rowErr.FIELD : "");
                                if (len(ef) and !structKeyExists(coveredFields, ef)) {
                                    var em = structKeyExists(rowErr, "error") ? rowErr.error : (structKeyExists(rowErr, "ERROR") ? rowErr.ERROR : "");
                                    arrayAppend(factsMap[row.row_id].errors, {
                                        "field": ef,
                                        "code": "REQUIRED",
                                        "message": em
                                    });
                                }
                            }
                        }
                    } catch (any e) {
                        // Invalid validation_summary JSON - skip
                    }
                }

                var rowData = {
                    "row_id": row.row_id,
                    "row_num": row.row_num,
                    "status": row.status,
                    "error_count": row.error_count,
                    "warning_count": row.warning_count,
                    "user_action": isNull(row.user_action) ? "" : row.user_action,
                    "created_audition_id": isNull(row.created_audition_id) ? 0 : row.created_audition_id,
                    "best_match_score": isNull(row.best_match_score) ? 0 : row.best_match_score,
                    "data": structKeyExists(factsMap, row.row_id) ? factsMap[row.row_id].data : {},
                    "validation": structKeyExists(factsMap, row.row_id) ? factsMap[row.row_id].validation : {},
                    "errors": structKeyExists(factsMap, row.row_id) ? factsMap[row.row_id].errors : []
                };

                if (!isNull(row.dupe_candidates_json) and len(row.dupe_candidates_json)) {
                    try {
                        var dupes = deserializeJSON(row.dupe_candidates_json);
                        rowData["dupe_count"] = arrayLen(dupes);
                    } catch (any e) {
                        rowData["dupe_count"] = 0;
                    }
                } else {
                    rowData["dupe_count"] = 0;
                }

                arrayAppend(rows, rowData);
            }

            var stats = getJobStats(arguments.job_id);

            return ok(
                data = {
                    rows: rows,
                    total: totalRows,
                    page: safePage,
                    page_size: safePageSize,
                    total_pages: totalPages,
                    stats: stats
                }
            );

        } catch (any e) {
            writeLog(file="import_auditions", text="[getRows] ERROR job_id=" & arguments.job_id & " message=" & e.message);
            return fail(code = "QUERY_ERROR", message = "Failed to load rows: " & e.message);
        }
    }

    public struct function getRowDetail(
        required numeric job_id,
        required numeric row_id,
        required numeric userid
    ) {
        try {
            var qRow = queryExecute(
                "SELECT r.*
                 FROM import_auditions_rows r
                 WHERE r.row_id = :row_id AND r.job_id = :job_id",
                {
                    row_id: { value: arguments.row_id, cfsqltype: "cf_sql_integer" },
                    job_id: { value: arguments.job_id, cfsqltype: "cf_sql_integer" }
                },
                { datasource: application.datasource }
            );
            if (structKeyExists(request, "perfSvcQueryCount")) request.perfSvcQueryCount++;

            if (qRow.recordCount eq 0) {
                return fail(code = "NOT_FOUND", message = "Row not found");
            }

            var row = qRow;

            // Fetch facts
            var qFacts = queryExecute(
                "SELECT f.fact_id, f.column_id, f.field_name, f.raw_value, f.normalized_value,
                        f.is_valid, f.validation_code, f.validation_message,
                        f.existing_value, f.has_conflict, f.user_choice
                 FROM import_auditions_facts f
                 WHERE f.row_id = :row_id
                 ORDER BY f.field_name",
                { row_id: { value: arguments.row_id, cfsqltype: "cf_sql_integer" } },
                { datasource: application.datasource }
            );
            if (structKeyExists(request, "perfSvcQueryCount")) request.perfSvcQueryCount++;

            var data = {};
            var validation = {};
            var errors = [];
            var facts = [];

            for (var fact in qFacts) {
                data[fact.field_name] = isNull(fact.normalized_value) ? "" : fact.normalized_value;
                validation[fact.field_name] = fact.is_valid ? true : false;

                if (!fact.is_valid and len(fact.validation_message)) {
                    arrayAppend(errors, {
                        "field": fact.field_name,
                        "code": isNull(fact.validation_code) ? "" : fact.validation_code,
                        "message": fact.validation_message
                    });
                }

                arrayAppend(facts, {
                    "fact_id": fact.fact_id,
                    "column_id": fact.column_id,
                    "field_name": fact.field_name,
                    "raw_value": isNull(fact.raw_value) ? "" : fact.raw_value,
                    "normalized_value": isNull(fact.normalized_value) ? "" : fact.normalized_value,
                    "is_valid": fact.is_valid,
                    "validation_code": isNull(fact.validation_code) ? "" : fact.validation_code,
                    "validation_message": isNull(fact.validation_message) ? "" : fact.validation_message,
                    "existing_value": isNull(fact.existing_value) ? "" : fact.existing_value,
                    "has_conflict": fact.has_conflict
                });
            }

            // Parse duplicates with audition info
            var duplicates = [];
            var warnings = [];

            if (!isNull(row.dupe_candidates_json) and len(row.dupe_candidates_json)) {
                try {
                    var rawDupes = deserializeJSON(row.dupe_candidates_json);
                    for (var dupe in rawDupes) {
                        var dupeInfo = {
                            "audition_id": structKeyExists(dupe, "audition_id") ? dupe.audition_id : 0,
                            "score": structKeyExists(dupe, "score") ? dupe.score : 0
                        };

                        // Lookup audition details
                        try {
                            var qAud = queryExecute(
                                "SELECT a.project_name, a.role_name, a.audition_date, a.casting_director
                                 FROM auditions a
                                 WHERE a.audition_id = :aid AND a.userid = :uid",
                                {
                                    aid: { value: dupeInfo.audition_id, cfsqltype: "cf_sql_integer" },
                                    uid: { value: arguments.userid, cfsqltype: "cf_sql_integer" }
                                },
                                { datasource: application.datasource }
                            );
                            if (structKeyExists(request, "perfSvcQueryCount")) request.perfSvcQueryCount++;
                            if (qAud.recordCount gt 0) {
                                dupeInfo["project_name"] = qAud.project_name;
                                dupeInfo["role_name"] = qAud.role_name;
                                dupeInfo["audition_date"] = isDate(qAud.audition_date) ? dateFormat(qAud.audition_date, "yyyy-mm-dd") : "";
                                dupeInfo["casting_director"] = qAud.casting_director;
                            }
                        } catch (any e) {
                            // Ignore lookup errors
                        }

                        arrayAppend(duplicates, dupeInfo);
                    }
                } catch (any e) {
                    arrayAppend(warnings, "Failed to parse duplicate candidates");
                }
            }

            var rowDetail = {
                "row_id": row.row_id,
                "row_num": row.row_num,
                "job_id": row.job_id,
                "status": row.status,
                "error_count": row.error_count,
                "warning_count": row.warning_count,
                "user_action": isNull(row.user_action) ? "" : row.user_action,
                "matched_audition_id": isNull(row.matched_audition_id) ? 0 : row.matched_audition_id,
                "best_match_score": isNull(row.best_match_score) ? 0 : row.best_match_score,
                "created_audition_id": isNull(row.created_audition_id) ? 0 : row.created_audition_id,
                "import_error": isNull(row.import_error) ? "" : row.import_error,
                "data": data,
                "validation": validation,
                "errors": errors,
                "facts": facts,
                "duplicates": duplicates,
                "warnings": warnings
            };

            return ok(data = { row: rowDetail });

        } catch (any e) {
            writeLog(file="import_auditions", text="[getRowDetail] ERROR job_id=" & arguments.job_id & " row_id=" & arguments.row_id & " message=" & e.message);
            return fail(code = "QUERY_ERROR", message = "Failed to load row detail: " & e.message);
        }
    }

    // ============================================================
    // ROW ACTION METHODS
    // ============================================================

    public struct function setRowAction(
        required numeric job_id,
        required numeric row_id,
        required string action,
        required numeric userid
    ) {
        try {
            var normalizedAction = lcase(trim(arguments.action));
            var dbAction = "";
            var newStatus = "";

            switch (normalizedAction) {
                case "ignore":
                case "skip":
                    dbAction = "skip";
                    newStatus = "ignored";
                    break;
                case "create":
                case "import_new":
                    dbAction = "import_new";
                    newStatus = "";
                    break;
                case "update":
                case "update_existing":
                    return fail(code = "UPDATE_NOT_SUPPORTED", message = "Update mode is not supported. Only new audition creation is available.");
                default:
                    return fail(code = "INVALID_ACTION", message = "Invalid action: " & normalizedAction);
            }

            var qRow = queryExecute(
                "SELECT r.row_id, r.status
                 FROM import_auditions_rows r
                 INNER JOIN import_auditions_jobs j ON r.job_id = j.job_id
                 WHERE r.row_id = :row_id AND r.job_id = :job_id AND j.userid = :userid",
                {
                    row_id: { value: arguments.row_id, cfsqltype: "cf_sql_integer" },
                    job_id: { value: arguments.job_id, cfsqltype: "cf_sql_integer" },
                    userid: { value: arguments.userid, cfsqltype: "cf_sql_integer" }
                },
                { datasource: application.datasource }
            );
            if (structKeyExists(request, "perfSvcQueryCount")) request.perfSvcQueryCount++;

            if (qRow.recordCount eq 0) {
                return fail(code = "NOT_FOUND", message = "Row not found or access denied");
            }

            if (listFindNoCase("imported,failed", qRow.status)) {
                return fail(code = "INVALID_STATE", message = "Cannot change action on imported rows");
            }

            if (dbAction eq "import_new" and qRow.status eq "ignored") {
                newStatus = "ready";
            }

            if (len(newStatus)) {
                queryExecute(
                    "UPDATE import_auditions_rows
                     SET user_action = :action, status = :status, user_action_at = NOW(), updated_at = NOW()
                     WHERE row_id = :row_id",
                    {
                        row_id: { value: arguments.row_id, cfsqltype: "cf_sql_integer" },
                        action: { value: dbAction, cfsqltype: "cf_sql_varchar" },
                        status: { value: newStatus, cfsqltype: "cf_sql_varchar" }
                    },
                    { datasource: application.datasource }
                );
                if (structKeyExists(request, "perfSvcQueryCount")) request.perfSvcQueryCount++;
            } else {
                queryExecute(
                    "UPDATE import_auditions_rows
                     SET user_action = :action, user_action_at = NOW(), updated_at = NOW()
                     WHERE row_id = :row_id",
                    {
                        row_id: { value: arguments.row_id, cfsqltype: "cf_sql_integer" },
                        action: { value: dbAction, cfsqltype: "cf_sql_varchar" }
                    },
                    { datasource: application.datasource }
                );
                if (structKeyExists(request, "perfSvcQueryCount")) request.perfSvcQueryCount++;
            }

            updateJobRowCounts(arguments.job_id);
            var stats = getJobStats(arguments.job_id);

            return ok(
                data = { row_id: arguments.row_id, action: dbAction, status: len(newStatus) ? newStatus : qRow.status, stats: stats },
                message = "Row action updated"
            );

        } catch (any e) {
            writeLog(file="import_auditions", text="[setRowAction] ERROR job_id=" & arguments.job_id & " row_id=" & arguments.row_id & " message=" & e.message);
            return fail(code = "UPDATE_ERROR", message = "Failed to update row action: " & e.message);
        }
    }

    public struct function bulkRowAction(
        required numeric job_id,
        required array row_ids,
        required string action,
        required numeric userid
    ) {
        try {
            if (arrayLen(arguments.row_ids) eq 0) {
                return fail(code = "MISSING_PARAMS", message = "No row IDs provided");
            }

            var normalizedAction = lcase(trim(arguments.action));
            var dbAction = "";
            var newStatus = "";

            switch (normalizedAction) {
                case "ignore":
                case "skip":
                    dbAction = "skip";
                    newStatus = "ignored";
                    break;
                case "create":
                case "import_new":
                    dbAction = "import_new";
                    newStatus = "";
                    break;
                case "update":
                case "update_existing":
                    return fail(code = "UPDATE_NOT_SUPPORTED", message = "Update mode is not supported.");
                default:
                    return fail(code = "INVALID_ACTION", message = "Invalid action: " & normalizedAction);
            }

            var safeIds = [];
            for (var id in arguments.row_ids) {
                if (isNumeric(id) and val(id) gt 0) {
                    arrayAppend(safeIds, val(id));
                }
            }

            if (arrayLen(safeIds) eq 0) {
                return fail(code = "MISSING_PARAMS", message = "No valid row IDs provided");
            }

            var updateSql = "";
            if (len(newStatus)) {
                updateSql = "
                    UPDATE import_auditions_rows r
                    INNER JOIN import_auditions_jobs j ON r.job_id = j.job_id
                    SET r.user_action = :action, r.status = :status,
                        r.user_action_at = NOW(), r.updated_at = NOW()
                    WHERE r.row_id IN (:safe_id_list)
                      AND r.job_id = :job_id AND j.userid = :userid
                      AND r.status NOT IN ('imported', 'failed')
                ";
            } else {
                updateSql = "
                    UPDATE import_auditions_rows r
                    INNER JOIN import_auditions_jobs j ON r.job_id = j.job_id
                    SET r.user_action = :action,
                        r.status = CASE WHEN r.status = 'ignored' THEN 'ready' ELSE r.status END,
                        r.user_action_at = NOW(), r.updated_at = NOW()
                    WHERE r.row_id IN (:safe_id_list)
                      AND r.job_id = :job_id AND j.userid = :userid
                      AND r.status NOT IN ('imported', 'failed')
                ";
            }

            var updateParams = {
                job_id: { value: arguments.job_id, cfsqltype: "cf_sql_integer" },
                userid: { value: arguments.userid, cfsqltype: "cf_sql_integer" },
                action: { value: dbAction, cfsqltype: "cf_sql_varchar" },
                safe_id_list: { value: arrayToList(safeIds), cfsqltype: "cf_sql_integer", list: true }
            };
            if (len(newStatus)) {
                updateParams.status = { value: newStatus, cfsqltype: "cf_sql_varchar" };
            }

            var result = {};
            queryExecute(updateSql, updateParams, { datasource: application.datasource, result: "result" });
            if (structKeyExists(request, "perfSvcQueryCount")) request.perfSvcQueryCount++;
            var updatedCount = structKeyExists(result, "recordCount") ? result.recordCount : arrayLen(safeIds);

            updateJobRowCounts(arguments.job_id);
            var stats = getJobStats(arguments.job_id);

            return ok(
                data = { updated_count: updatedCount, requested_count: arrayLen(safeIds), action: dbAction, stats: stats },
                message = updatedCount & " row(s) updated"
            );

        } catch (any e) {
            writeLog(file="import_auditions", text="[bulkRowAction] ERROR job_id=" & arguments.job_id & " message=" & e.message);
            return fail(code = "UPDATE_ERROR", message = "Failed to update rows: " & e.message);
        }
    }

    // ============================================================
    // HELPER METHODS
    // ============================================================

    private void function updateJobRowCounts(required numeric job_id) {
        try {
            queryExecute(
                "UPDATE import_auditions_jobs j
                 SET j.valid_rows = (SELECT COUNT(*) FROM import_auditions_rows WHERE job_id = j.job_id AND status = 'ready'),
                     j.problem_rows = (SELECT COUNT(*) FROM import_auditions_rows WHERE job_id = j.job_id AND status = 'problem'),
                     j.dupe_rows = (SELECT COUNT(*) FROM import_auditions_rows WHERE job_id = j.job_id AND status = 'dupe'),
                     j.skipped_rows = (SELECT COUNT(*) FROM import_auditions_rows WHERE job_id = j.job_id AND status = 'ignored'),
                     j.imported_rows = (SELECT COUNT(*) FROM import_auditions_rows WHERE job_id = j.job_id AND status = 'imported'),
                     j.updated_at = NOW()
                 WHERE j.job_id = :job_id",
                { job_id: { value: arguments.job_id, cfsqltype: "cf_sql_integer" } },
                { datasource: application.datasource }
            );
            if (structKeyExists(request, "perfSvcQueryCount")) request.perfSvcQueryCount++;
        } catch (any e) {
            // Ignore errors
        }
    }

    /**
     * Update facts for a row and recompute status.
     */
    public struct function updateRowFacts(
        required numeric job_id,
        required numeric row_id,
        required struct fields,
        required numeric userid
    ) {
        try {
            var qRow = queryExecute(
                "SELECT r.row_id, r.status, r.dupe_candidates_json
                 FROM import_auditions_rows r
                 INNER JOIN import_auditions_jobs j ON r.job_id = j.job_id
                 WHERE r.row_id = :row_id AND r.job_id = :job_id AND j.userid = :userid",
                {
                    row_id: { value: arguments.row_id, cfsqltype: "cf_sql_integer" },
                    job_id: { value: arguments.job_id, cfsqltype: "cf_sql_integer" },
                    userid: { value: arguments.userid, cfsqltype: "cf_sql_integer" }
                },
                { datasource: application.datasource }
            );
            if (structKeyExists(request, "perfSvcQueryCount")) request.perfSvcQueryCount++;

            if (qRow.recordCount eq 0) {
                return fail(code = "NOT_FOUND", message = "Row not found or access denied");
            }

            if (listFindNoCase("imported,failed", qRow.status)) {
                return fail(code = "INVALID_STATE", message = "Cannot edit rows that have been imported");
            }

            var updatedFields = [];

            // Ticket 2822: the review grid sends the Category and Subcategory selects together
            // (audcatid + audsubcatid). Validate the pair before anything is written; an
            // incompatible or unknown pair rejects the whole request.
            var fieldsToWrite = duplicate(arguments.fields);
            var categoryPairInRequest = structKeyExists(fieldsToWrite, "audcatid") or structKeyExists(fieldsToWrite, "audsubcatid");
            if (categoryPairInRequest) {
                var reqCatText = structKeyExists(fieldsToWrite, "audcatid") and isSimpleValue(fieldsToWrite.audcatid) ? trim(fieldsToWrite.audcatid) : "";
                var reqSubText = structKeyExists(fieldsToWrite, "audsubcatid") and isSimpleValue(fieldsToWrite.audsubcatid) ? trim(fieldsToWrite.audsubcatid) : "";
                if ((len(reqCatText) and not reFind("^[0-9]{1,9}$", reqCatText)) or (len(reqSubText) and not reFind("^[0-9]{1,9}$", reqSubText))) {
                    return fail(code = "VALIDATION_ERROR", message = "Invalid category selection");
                }
                var reqCatId = val(reqCatText);
                var reqSubId = val(reqSubText);

                if (!structKeyExists(fieldsToWrite, "audsubcatid") and reqCatId gt 0) {
                    // Category sent on its own: keep the stored subcategory only while it still
                    // belongs to the chosen category, otherwise clear it.
                    var storedSubId = val(getRowFactValue(arguments.row_id, "audsubcatid"));
                    if (storedSubId gt 0) {
                        var storedPairCheck = validateCategoryPair(reqCatId, storedSubId);
                        if (storedPairCheck.valid) reqSubId = storedSubId;
                    }
                }

                var pairCheck = validateCategoryPair(reqCatId, reqSubId);
                if (!pairCheck.valid) {
                    return fail(code = "VALIDATION_ERROR", message = pairCheck.message, data = { "field": "audsubcatid", "reason": pairCheck.code });
                }
                // Store the category that the subcategory really belongs to.
                fieldsToWrite["audcatid"] = pairCheck.audcatid gt 0 ? toString(pairCheck.audcatid) : "";
                fieldsToWrite["audsubcatid"] = pairCheck.audsubcatid gt 0 ? toString(pairCheck.audsubcatid) : "";
            }

            for (var fieldName in fieldsToWrite) {
                var newValue = fieldsToWrite[fieldName];
                var isValid = true;
                var normalizedVal = trim(newValue);
                var errCode = "";
                var errMsg = "";

                // Basic audition field validation
                switch (fieldName) {
                    case "contact_email":
                        if (len(normalizedVal) and not reFindNoCase("^[A-Z0-9._%+\-]+@[A-Z0-9.\-]+\.[A-Z]{2,}$", normalizedVal)) {
                            isValid = false;
                            errCode = "INVALID_EMAIL";
                            errMsg = "Invalid email format";
                        }
                        break;
                    case "audition_date":
                    case "callback_date":
                    case "booking_date":
                        if (len(normalizedVal)) {
                            try {
                                normalizedVal = dateFormat(parseDateTime(normalizedVal), "yyyy-mm-dd");
                            } catch (any e) {
                                isValid = false;
                                errCode = "INVALID_DATE";
                                errMsg = "Invalid date format";
                            }
                        }
                        break;
                    case "medium":
                        if (len(normalizedVal) and not listFindNoCase("film,television,theater,commercial,industrial,new media,voiceover,print,music video,web series,short film,student film,other", normalizedVal)) {
                            isValid = false;
                            errCode = "INVALID_MEDIUM";
                            errMsg = "Must be one of: film, television, theater, commercial, industrial, new media, voiceover, print, music video, web series, short film, student film, other";
                        }
                        break;
                    case "status":
                        if (len(normalizedVal) and not listFindNoCase("scheduled,completed,callback,booked,pass,confirmed,cancelled,pending", normalizedVal)) {
                            isValid = false;
                            errCode = "INVALID_STATUS";
                            errMsg = "Must be one of: scheduled, completed, callback, booked, pass, confirmed, cancelled, pending";
                        }
                        break;
                    case "self_tape":
                        if (len(normalizedVal)) {
                            normalizedVal = listFindNoCase("yes,true,1,y", normalizedVal) ? "1" : "0";
                        }
                        break;
                    case "category":
                        // Category text is accepted and also resolved to an audsubcatid
                        // here so the review grid's required-category check clears when a
                        // user types a category name in the edit modal (matches the
                        // import-time resolution in ajax/import-auditions/recompute.cfm).
                        // Skip if the row already has an explicit audsubcatid so a typed
                        // name never clobbers a dropdown selection.
                        // Ticket 2822: when the request carries the Category / Subcategory
                        // selects, those are authoritative and the text is stored as typed only.
                        if (len(normalizedVal) and not categoryPairInRequest) {
                            try {
                                var qExplicitCat = queryExecute(
                                    "SELECT normalized_value FROM import_auditions_facts
                                     WHERE row_id = :row_id AND field_name = 'audsubcatid'
                                       AND normalized_value IS NOT NULL AND normalized_value != '' AND normalized_value != '0'",
                                    { row_id: { value: arguments.row_id, cfsqltype: "cf_sql_integer" } },
                                    { datasource: application.datasource }
                                );
                                if (structKeyExists(request, "perfSvcQueryCount")) request.perfSvcQueryCount++;
                                if (qExplicitCat.recordCount eq 0) {
                                    var resolvedSubCatId = resolveCategoryToSubCatId(normalizedVal);
                                    if (resolvedSubCatId gt 0) {
                                        queryExecute(
                                            "INSERT INTO import_auditions_facts (row_id, column_id, field_name, raw_value, normalized_value, is_valid, updated_at)
                                             VALUES (:row_id, 0, 'audsubcatid', :val, :val, 1, NOW())
                                             ON DUPLICATE KEY UPDATE
                                                 normalized_value = :val, raw_value = :val, is_valid = 1,
                                                 validation_code = NULL, validation_message = NULL, updated_at = NOW()",
                                            {
                                                row_id: { value: arguments.row_id, cfsqltype: "cf_sql_integer" },
                                                val: { value: resolvedSubCatId, cfsqltype: "cf_sql_varchar" }
                                            },
                                            { datasource: application.datasource }
                                        );
                                        if (structKeyExists(request, "perfSvcQueryCount")) request.perfSvcQueryCount++;
                                        // Ticket 2822: keep the Category select in step with it.
                                        var resolvedPair = validateCategoryPair(0, resolvedSubCatId);
                                        upsertRowFact(arguments.row_id, "audcatid", resolvedPair.audcatid);
                                    }
                                }
                            } catch (any eCat) {
                                // resolution failed; leave category as typed, required-check will flag it
                            }
                        }
                        break;
                    case "audcatid":
                    case "audsubcatid":
                        // Ticket 2822: any active subcategory is allowed (was: "Other" only).
                        // The pair was validated by validateCategoryPair() before this loop.
                        break;
                }

                // Upsert the fact (unique key: row_id + field_name)
                queryExecute(
                    "INSERT INTO import_auditions_facts (row_id, column_id, field_name, raw_value, normalized_value, is_valid, validation_code, validation_message, updated_at)
                     SELECT :row_id, COALESCE(c.column_id, 0), :field_name, :raw_value, :normalized_value, :is_valid, :validation_code, :validation_message, NOW()
                     FROM (SELECT 1) AS dummy
                     LEFT JOIN import_auditions_columns c ON c.job_id = :job_id AND c.mapped_field = :field_name
                     ON DUPLICATE KEY UPDATE
                         column_id = VALUES(column_id),
                         raw_value = :raw_value,
                         normalized_value = :normalized_value,
                         is_valid = :is_valid,
                         validation_code = :validation_code,
                         validation_message = :validation_message,
                         updated_at = NOW()",
                    {
                        row_id: { value: arguments.row_id, cfsqltype: "cf_sql_integer" },
                        job_id: { value: arguments.job_id, cfsqltype: "cf_sql_integer" },
                        field_name: { value: fieldName, cfsqltype: "cf_sql_varchar" },
                        raw_value: { value: newValue, cfsqltype: "cf_sql_varchar", null: !len(newValue) },
                        normalized_value: { value: normalizedVal, cfsqltype: "cf_sql_varchar", null: !len(normalizedVal) },
                        is_valid: { value: isValid ? 1 : 0, cfsqltype: "cf_sql_integer" },
                        validation_code: { value: errCode, cfsqltype: "cf_sql_varchar", null: isValid },
                        validation_message: { value: errMsg, cfsqltype: "cf_sql_varchar", null: isValid }
                    },
                    { datasource: application.datasource }
                );
                if (structKeyExists(request, "perfSvcQueryCount")) request.perfSvcQueryCount++;

                arrayAppend(updatedFields, fieldName);
            }

            // Recompute row status
            var qErrors = queryExecute(
                "SELECT COUNT(*) as cnt FROM import_auditions_facts WHERE row_id = :row_id AND is_valid = 0",
                { row_id: { value: arguments.row_id, cfsqltype: "cf_sql_integer" } },
                { datasource: application.datasource }
            );
            if (structKeyExists(request, "perfSvcQueryCount")) request.perfSvcQueryCount++;

            // Check for missing required audsubcatid
            var qHasCat = queryExecute(
                "SELECT normalized_value FROM import_auditions_facts
                 WHERE row_id = :row_id AND field_name = 'audsubcatid'
                   AND normalized_value IS NOT NULL AND normalized_value != '' AND normalized_value != '0'",
                { row_id: { value: arguments.row_id, cfsqltype: "cf_sql_integer" } },
                { datasource: application.datasource }
            );
            if (structKeyExists(request, "perfSvcQueryCount")) request.perfSvcQueryCount++;
            var missingCategory = (qHasCat.recordCount eq 0);

            // If category is missing, ensure an invalid fact exists so the error is visible in the UI
            if (missingCategory) {
                // Ticket 2822: say so when the row HAS category text that was not recognised.
                var qTypedCat = queryExecute(
                    "SELECT normalized_value FROM import_auditions_facts
                     WHERE row_id = :row_id AND field_name = 'category'",
                    { row_id: { value: arguments.row_id, cfsqltype: "cf_sql_integer" } },
                    { datasource: application.datasource }
                );
                if (structKeyExists(request, "perfSvcQueryCount")) request.perfSvcQueryCount++;
                var missingCatMsg = missingCategoryMessage(qTypedCat.recordCount ? qTypedCat.normalized_value : "");
                // Ticket 2822: a category is chosen in the grid but its subcategory is not yet.
                if (val(getRowFactValue(arguments.row_id, "audcatid")) gt 0) {
                    missingCatMsg = missingSubcategoryMessage();
                }
                queryExecute(
                    "INSERT INTO import_auditions_facts (row_id, column_id, field_name, raw_value, normalized_value, is_valid, validation_code, validation_message, updated_at)
                     VALUES (:row_id, 0, 'audsubcatid', '', '', 0, 'REQUIRED', :msg, NOW())
                     ON DUPLICATE KEY UPDATE
                         is_valid = IF(normalized_value IS NULL OR normalized_value = '' OR normalized_value = '0', 0, is_valid),
                         validation_code = IF(normalized_value IS NULL OR normalized_value = '' OR normalized_value = '0', 'REQUIRED', validation_code),
                         validation_message = IF(normalized_value IS NULL OR normalized_value = '' OR normalized_value = '0', :msg, validation_message),
                         updated_at = NOW()",
                    {
                        row_id: { value: arguments.row_id, cfsqltype: "cf_sql_integer" },
                        msg: { value: missingCatMsg, cfsqltype: "cf_sql_varchar" }
                    },
                    { datasource: application.datasource }
                );
                if (structKeyExists(request, "perfSvcQueryCount")) request.perfSvcQueryCount++;
            }

            var newStatus = "ready";
            if (qErrors.cnt gt 0 or missingCategory) {
                newStatus = "problem";
            } else if (!isNull(qRow.dupe_candidates_json) and len(qRow.dupe_candidates_json)) {
                try {
                    var dupes = deserializeJSON(qRow.dupe_candidates_json);
                    if (isArray(dupes) and arrayLen(dupes) gt 0) {
                        newStatus = "dupe";
                    }
                } catch (any e) {}
            }

            queryExecute(
                "UPDATE import_auditions_rows
                 SET status = :status,
                     error_count = (SELECT COUNT(*) FROM import_auditions_facts WHERE row_id = :row_id AND is_valid = 0),
                     updated_at = NOW()
                 WHERE row_id = :row_id",
                {
                    row_id: { value: arguments.row_id, cfsqltype: "cf_sql_integer" },
                    status: { value: newStatus, cfsqltype: "cf_sql_varchar" }
                },
                { datasource: application.datasource }
            );
            if (structKeyExists(request, "perfSvcQueryCount")) request.perfSvcQueryCount++;

            updateJobRowCounts(arguments.job_id);

            return getRowDetail(arguments.job_id, arguments.row_id, arguments.userid);

        } catch (any e) {
            writeLog(file="import_auditions", text="[updateRowFacts] ERROR job_id=" & arguments.job_id & " row_id=" & arguments.row_id & " message=" & e.message);
            return fail(code = "UPDATE_ERROR", message = "Failed to update row: " & e.message);
        }
    }

    // =============================================================
    // FINALIZE JOB
    // =============================================================

    /**
     * Finalize a job: process all eligible rows into production auditions table.
     * Per-row transactions. Idempotent via import_auditions_row_results UNIQUE(row_id).
     */
    public struct function finalizeJob(required numeric job_id, required numeric userid) {
        var startTime = getTickCount();
        var lockToken = createUUID();
        writeLog(file="import_auditions", text="[finalizeJob] START job_id=" & arguments.job_id & " userid=" & arguments.userid);

        var counts = {
            "attempted": 0,
            "imported_new": 0,
            "skipped_already_imported": 0,
            "skipped_ignored": 0,
            "skipped_not_ready": 0,
            "failed": 0
        };
        var failures = [];
        var warnings = [];

        try {
            // A) Acquire job lock (transitions status to 'finalizing')
            var lockResult = acquireJobLock(
                job_id = arguments.job_id,
                userid = arguments.userid,
                lock_token = lockToken,
                lock_purpose = "finalize"
            );

            if (!lockResult.acquired) {
                var jobCheck = getJobForUser(arguments.job_id, arguments.userid);
                if (jobCheck.success && jobCheck.data.job.status eq "finalizing") {
                    return fail(code = "ALREADY_RUNNING", message = "Finalize is already in progress for this job.", data = { job_id: arguments.job_id });
                }
                if (jobCheck.success && jobCheck.data.job.status eq "completed") {
                    return fail(code = "ALREADY_COMPLETED", message = "This job has already been finalized.", data = { job_id: arguments.job_id });
                }
                return fail(code = "LOCK_FAILED", message = lockResult.message, data = { job_id: arguments.job_id });
            }

            logEvent(job_id = arguments.job_id, userid = arguments.userid, event_type = "finalize_started", detail = { lock_token: lockToken });

            // A2) Verify required lookup data exists before processing any rows
            var qRoleTypeCheck = queryExecute(
                "SELECT COUNT(*) as cnt FROM audroletypes WHERE audroletypeid = 1",
                {}, { datasource: application.datasource }
            );
            if (structKeyExists(request, "perfSvcQueryCount")) request.perfSvcQueryCount++;
            var qStepCheck = queryExecute(
                "SELECT COUNT(*) as cnt FROM audsteps WHERE audstepid = 1",
                {}, { datasource: application.datasource }
            );
            if (structKeyExists(request, "perfSvcQueryCount")) request.perfSvcQueryCount++;
            if (qRoleTypeCheck.cnt eq 0 or qStepCheck.cnt eq 0) {
                releaseJobLock(job_id = arguments.job_id, userid = arguments.userid, lock_token = lockToken);
                return fail(
                    code = "MISSING_LOOKUP_DATA",
                    message = "Required lookup data missing: audRoleTypeID=1 or audStepID=1 not found. Contact support.",
                    data = { job_id: arguments.job_id, roleTypeExists: qRoleTypeCheck.cnt gt 0, stepExists: qStepCheck.cnt gt 0 }
                );
            }

            // B) Reset rows that failed from a prior finalize attempt so they can be retried
            var qReset = {};
            queryExecute(
                "UPDATE import_auditions_rows
                 SET status = 'ready', import_error = NULL, updated_at = NOW()
                 WHERE job_id = :job_id AND status = 'failed' AND created_audition_id IS NULL",
                { job_id: { value: arguments.job_id, cfsqltype: "cf_sql_integer" } },
                { datasource: application.datasource, result: "qReset" }
            );
            if (structKeyExists(request, "perfSvcQueryCount")) request.perfSvcQueryCount++;
            if (qReset.recordCount gt 0) {
                writeLog(file="import_auditions", text="[finalizeJob] RESET_FAILED_ROWS job_id=" & arguments.job_id & " count=" & qReset.recordCount);
            }

            // C) Fetch rows eligible for import
            var qRows = queryExecute(
                "SELECT r.row_id, r.row_num, r.status, r.user_action, r.created_audition_id
                 FROM import_auditions_rows r
                 WHERE r.job_id = :job_id
                   AND (
                       r.status = 'ready'
                       OR (r.status = 'dupe' AND r.user_action = 'import_new')
                   )
                 ORDER BY r.row_num ASC",
                { job_id: { value: arguments.job_id, cfsqltype: "cf_sql_integer" } },
                { datasource: application.datasource }
            );
            if (structKeyExists(request, "perfSvcQueryCount")) request.perfSvcQueryCount++;

            counts.attempted = qRows.recordCount;

            if (qRows.recordCount eq 0) {
                releaseJobLock(job_id = arguments.job_id, userid = arguments.userid, lock_token = lockToken);
                logEvent(job_id = arguments.job_id, userid = arguments.userid, event_type = "finalize_no_rows", detail = { counts: counts });
                return fail(code = "NO_ROWS_ELIGIBLE", message = "No rows are eligible for import. Please review and approve rows before finalizing.", data = { counts: counts });
            }

            // D) Process each row
            for (var row in qRows) {
                var rowResult = processRowForImport(
                    row_id = row.row_id,
                    job_id = arguments.job_id,
                    userid = arguments.userid,
                    row_status = row.status,
                    user_action = row.user_action,
                    existing_audition_id = row.created_audition_id
                );

                writeLog(file="import_auditions", text="[finalizeJob] ROW_PROCESSED job_id=" & arguments.job_id & " row_id=" & row.row_id & " success=" & rowResult.success & " action=" & (structKeyExists(rowResult, "action") ? rowResult.action : "n/a"));

                if (rowResult.success) {
                    switch (rowResult.action) {
                        case "created":
                            counts.imported_new++;
                            break;
                        case "skipped_already_imported":
                            counts.skipped_already_imported++;
                            break;
                        case "skipped_ignored":
                            counts.skipped_ignored++;
                            break;
                        case "skipped_not_ready":
                            counts.skipped_not_ready++;
                            break;
                    }
                } else {
                    counts.failed++;
                    arrayAppend(failures, {
                        "row_id": row.row_id,
                        "row_num": row.row_num,
                        "code": rowResult.code,
                        "message": rowResult.message
                    });
                }
            }

            // E) Update job status based on results
            if (counts.imported_new gt 0) {
                setJobStatus(job_id = arguments.job_id, userid = arguments.userid, new_status = "completed");
            } else if (counts.skipped_already_imported gt 0 && counts.failed eq 0) {
                setJobStatus(job_id = arguments.job_id, userid = arguments.userid, new_status = "completed");
                arrayAppend(warnings, "All eligible rows were already imported from a previous run.");
            } else {
                logEvent(job_id = arguments.job_id, userid = arguments.userid, event_type = "finalize_all_failed", detail = { counts: counts, failures_count: arrayLen(failures) });
                releaseJobLock(job_id = arguments.job_id, userid = arguments.userid, lock_token = lockToken);
                arrayAppend(warnings, "No auditions were successfully imported. Job returned to review status.");
            }

            updateFinalCounts(arguments.job_id, counts);

            var elapsedMs = getTickCount() - startTime;
            logEvent(job_id = arguments.job_id, userid = arguments.userid, event_type = "finalize_completed", detail = { counts: counts, elapsed_ms: elapsedMs, failure_count: arrayLen(failures) });
            writeLog(file="import_auditions", text="[finalizeJob] COMPLETED job_id=" & arguments.job_id & " imported=" & counts.imported_new & " failed=" & counts.failed & " skipped=" & counts.skipped_already_imported & " elapsed_ms=" & elapsedMs);

            // TAO-CAL-01: finalize inserts rows into events_tbl; rebuild user ICS.
            if (counts.imported_new gt 0) {
                try {
                    request.svc("EventService").fireIcsRegen(arguments.userid);
                } catch (any icsErr) {
                    writeLog(file="ics_service", type="error",
                        text="finalizeJob ics regen hook fail: userid=" & arguments.userid & " msg=" & left(icsErr.message, 200));
                }
            }

            var message = "Finalize completed. " & counts.imported_new & " auditions created.";
            if (counts.skipped_already_imported gt 0) { message &= " " & counts.skipped_already_imported & " already imported."; }
            if (counts.failed gt 0) { message &= " " & counts.failed & " failed."; }

            return ok(data = { counts: counts, failures: failures, warnings: warnings, elapsed_ms: elapsedMs }, message = message);

        } catch (any e) {
            logEvent(job_id = arguments.job_id, userid = arguments.userid, event_type = "finalize_error", detail = { error: e.message, detail: e.detail });
            writeLog(file="import_auditions", text="[finalizeJob] ERROR job_id=" & arguments.job_id & " message=" & e.message);
            try { releaseJobLock(job_id = arguments.job_id, userid = arguments.userid, lock_token = lockToken); } catch (any lockErr) {}
            return fail(code = "INTERNAL_ERROR", message = "Finalize failed: " & e.message, data = { job_id: arguments.job_id });
        }
    }

    // =============================================================
    // EVENT STATUS MAPPING
    // =============================================================

    private string function mapStatusToEventStatus(required string importStatus) {
        switch (lcase(arguments.importStatus)) {
            case "completed": case "callback": case "booked": case "pass":
                return "Completed";
            default:
                return "Active";
        }
    }

    // =============================================================
    // PROCESS SINGLE ROW FOR IMPORT (per-row transaction)
    // =============================================================

    private struct function processRowForImport(
        required numeric row_id,
        required numeric job_id,
        required numeric userid,
        required string row_status,
        string user_action = "",
        any existing_audition_id = ""
    ) {
        try {
            // A) Idempotency check: Always check row_results table to prevent
            //    duplicate creates on retry after partial transaction failure.
            //    If a prior attempt created records but the transaction rolled back
            //    before updating import_auditions_rows.created_audition_id, the row
            //    would still have NULL existing_audition_id — so we check row_results
            //    unconditionally instead of gating on existing_audition_id.
            var qExistingResult = queryExecute(
                "SELECT result_id, action_taken, audition_id
                 FROM import_auditions_row_results WHERE row_id = :row_id",
                { row_id: { value: arguments.row_id, cfsqltype: "cf_sql_integer" } },
                { datasource: application.datasource }
            );
            if (structKeyExists(request, "perfSvcQueryCount")) request.perfSvcQueryCount++;
            if (qExistingResult.recordCount gt 0 && qExistingResult.action_taken eq "created") {
                return { "success": true, "action": "skipped_already_imported", "audition_id": qExistingResult.audition_id };
            }
            // If prior attempt was "failed", allow retry by continuing

            // B) Load valid facts for this row
            var qFacts = queryExecute(
                "SELECT f.fact_id, f.field_name, f.normalized_value, f.is_valid
                 FROM import_auditions_facts f
                 WHERE f.row_id = :row_id AND f.is_valid = 1
                   AND f.normalized_value IS NOT NULL AND f.normalized_value != ''",
                { row_id: { value: arguments.row_id, cfsqltype: "cf_sql_integer" } },
                { datasource: application.datasource }
            );
            if (structKeyExists(request, "perfSvcQueryCount")) request.perfSvcQueryCount++;

            if (qFacts.recordCount eq 0) {
                recordRowResult(row_id = arguments.row_id, job_id = arguments.job_id, action_taken = "failed", error_code = "NO_VALID_FACTS", error_message = "No valid fields to import");
                return { "success": false, "code": "NO_VALID_FACTS", "message": "Row has no valid fields to import" };
            }

            // C) Build audition data from facts
            var audData = {
                "project_name": "", "role_name": "", "casting_director": "", "agency": "",
                "audition_date": "", "audition_time": "", "location": "", "medium": "",
                "status": "", "callback_date": "", "booking_date": "", "self_tape": "0",
                "notes": "", "contact_name": "", "contact_email": "", "category": "",
                "audsubcatid": "", "audcatid": ""
            };

            for (var fact in qFacts) {
                if (structKeyExists(audData, fact.field_name)) {
                    audData[fact.field_name] = fact.normalized_value;
                }
            }

            // Validate minimum: need at least project_name
            if (!len(trim(audData.project_name))) {
                recordRowResult(row_id = arguments.row_id, job_id = arguments.job_id, action_taken = "failed", error_code = "MISSING_PROJECT", error_message = "Project name is required");
                return { "success": false, "code": "MISSING_PROJECT", "message": "Project name is required" };
            }

            // D) Resolve contact by name (email-based resolution removed 2026-07-03,
            //    WO-PHONEBOOK -- it referenced a nonexistent 'phonebook' table and threw
            //    ER_NO_SUCH_TABLE for every email-bearing row; never-functional since
            //    2026-03-12. See docs/plans/evidence/2026-07-03-wo-phonebook-recon.md.)
            var contactId = 0;

            if (contactId eq 0 && len(trim(audData.contact_name))) {
                var qContact2 = queryExecute(
                    "SELECT contactid FROM contactdetails
                     WHERE userid = :userid AND contactFullName = :name AND IsDeleted = 0
                     LIMIT 1",
                    {
                        userid: { value: arguments.userid, cfsqltype: "cf_sql_integer" },
                        name: { value: trim(audData.contact_name), cfsqltype: "cf_sql_varchar" }
                    },
                    { datasource: application.datasource }
                );
                if (structKeyExists(request, "perfSvcQueryCount")) request.perfSvcQueryCount++;
                if (qContact2.recordCount gt 0) {
                    contactId = qContact2.contactid;
                }
            }

            // D1b) Resolve casting director contact for project linking
            var castingContactId = 0;
            if (len(trim(audData.casting_director))) {
                var qCastingContact = queryExecute(
                    "SELECT contactid FROM contactdetails
                     WHERE userid = :userid AND contactFullName = :name AND IsDeleted = 0
                     LIMIT 1",
                    {
                        userid: { value: arguments.userid, cfsqltype: "cf_sql_integer" },
                        name: { value: trim(audData.casting_director), cfsqltype: "cf_sql_varchar" }
                    },
                    { datasource: application.datasource }
                );
                if (structKeyExists(request, "perfSvcQueryCount")) request.perfSvcQueryCount++;
                if (qCastingContact.recordCount gt 0) {
                    castingContactId = qCastingContact.contactid;
                }
            }

            // D2) Resolve category - prefer explicit audsubcatid fact, fall back to text resolution
            var audSubCatId = 0;
            if (len(trim(audData.audsubcatid)) and val(audData.audsubcatid) gt 0) {
                audSubCatId = val(audData.audsubcatid);
            } else if (len(trim(audData.category))) {
                audSubCatId = resolveCategoryToSubCatId(audData.category);
            }

            // audsubcatid is required for import
            if (audSubCatId eq 0) {
                recordRowResult(row_id = arguments.row_id, job_id = arguments.job_id, action_taken = "failed", error_code = "MISSING_CATEGORY", error_message = "Audition category is required");
                return { "success": false, "code": "MISSING_CATEGORY", "message": "Audition category is required" };
            }

            // Ticket 2822: never write a subcategory that is unknown, inactive, or that does not
            // belong to the category chosen in the review grid.
            var finalPairCheck = validateCategoryPair(val(audData.audcatid), audSubCatId);
            if (!finalPairCheck.valid) {
                recordRowResult(row_id = arguments.row_id, job_id = arguments.job_id, action_taken = "failed", error_code = finalPairCheck.code, error_message = finalPairCheck.message);
                return { "success": false, "code": finalPairCheck.code, "message": finalPairCheck.message };
            }

            // D3) Determine event date (default to today if no date provided)
            var eventDate = len(trim(audData.audition_date)) ? audData.audition_date : dateFormat(now(), "yyyy-mm-dd");

            // E) Create audition records in the real tables (audprojects -> audroles -> events_tbl)
            var newProjectId = 0;
            var newRoleId = 0;
            var newEventId = 0;
            var fieldsWritten = 0;

            transaction {
                // E1) INSERT into audprojects (the real project table)
                // Use casting director contact if found, otherwise fall back to row contact
                var projectContactId = castingContactId gt 0 ? castingContactId : contactId;
                var qProjectResult = {};
                queryExecute(
                    "INSERT INTO audprojects (
                        projName, projDescription, userid, audSubCatID,
                        isDeleted, isDirect, contactid, projdate, audprojectdate
                    ) VALUES (
                        :projName, :projDescription, :userid, :audSubCatID,
                        0, 0, :contactid, :projdate, :projdate
                    )",
                    {
                        projName: { value: left(trim(audData.project_name), 500), cfsqltype: "cf_sql_varchar" },
                        // The import has no Project Description/logline field. Leave it NULL.
                        // The mapped "notes" value is written to the audition Notes log below (E4b),
                        // NOT into projDescription (which is the logline shown on the audition page).
                        projDescription: { value: "", cfsqltype: "cf_sql_longvarchar", null: true },
                        userid: { value: arguments.userid, cfsqltype: "cf_sql_integer" },
                        audSubCatID: { value: audSubCatId, cfsqltype: "cf_sql_integer" },
                        contactid: { value: projectContactId, cfsqltype: "cf_sql_integer", null: projectContactId eq 0 },
                        projdate: { value: eventDate, cfsqltype: "cf_sql_date" }
                    },
                    { datasource: application.datasource, result: "qProjectResult" }
                );
                if (structKeyExists(request, "perfSvcQueryCount")) request.perfSvcQueryCount++;
                newProjectId = qProjectResult.generatedKey;

                // E2) INSERT into audroles (linked to project)
                var roleName = len(trim(audData.role_name)) ? left(trim(audData.role_name), 500) : "Imported Role";
                var qRoleResult = {};
                queryExecute(
                    "INSERT INTO audroles (
                        audRoleName, audprojectID, audRoleTypeID,
                        charDescription, userid, isDeleted, isBooked
                    ) VALUES (
                        :roleName, :projectId, 1,
                        :charDescription, :userid, 0, 0
                    )",
                    {
                        roleName: { value: roleName, cfsqltype: "cf_sql_varchar" },
                        projectId: { value: newProjectId, cfsqltype: "cf_sql_integer" },
                        // The import has no Character Description field. Leave it NULL; the mapped
                        // "notes" value goes to the audition Notes log below (E4b), not here.
                        charDescription: { value: "", cfsqltype: "cf_sql_longvarchar", null: true },
                        userid: { value: arguments.userid, cfsqltype: "cf_sql_integer" }
                    },
                    { datasource: application.datasource, result: "qRoleResult" }
                );
                if (structKeyExists(request, "perfSvcQueryCount")) request.perfSvcQueryCount++;
                newRoleId = qRoleResult.generatedKey;

                // E3) INSERT into events_tbl (linked to role - the actual audition event)
                var qEventResult = {};
                // Determine audition type: 2 = Self-Tape, 1 = In-Person (default)
                var audTypeId = (audData.self_tape eq "1") ? 2 : 1;

                queryExecute(
                    "INSERT INTO events_tbl (
                        userid, audRoleID, eventtitle,
                        eventStart, eventStartTime,
                        audLocation, audStepID, eventstatus, audTypeID,
                        isDeleted
                    ) VALUES (
                        :userid, :roleId, :eventtitle,
                        :eventStart, :eventStartTime,
                        :audLocation, :audStepID, :eventstatus, :audTypeID,
                        0
                    )",
                    {
                        userid: { value: arguments.userid, cfsqltype: "cf_sql_integer" },
                        roleId: { value: newRoleId, cfsqltype: "cf_sql_integer" },
                        eventtitle: { value: left(trim(audData.project_name), 500), cfsqltype: "cf_sql_varchar" },
                        eventStart: { value: eventDate, cfsqltype: "cf_sql_date" },
                        eventStartTime: { value: audData.audition_time, cfsqltype: "cf_sql_time", null: !len(trim(audData.audition_time)) },
                        audLocation: { value: audData.location, cfsqltype: "cf_sql_varchar", null: !len(trim(audData.location)) },
                        audStepID: { value: 1, cfsqltype: "cf_sql_integer" },
                        eventstatus: { value: mapStatusToEventStatus(len(audData.status) ? audData.status : "scheduled"), cfsqltype: "cf_sql_varchar" },
                        audTypeID: { value: audTypeId, cfsqltype: "cf_sql_integer" }
                    },
                    { datasource: application.datasource, result: "qEventResult" }
                );
                if (structKeyExists(request, "perfSvcQueryCount")) request.perfSvcQueryCount++;
                newEventId = qEventResult.generatedKey;

                // E4) Also write to flat auditions table (backward-compat for dupe detection)
                queryExecute(
                    "INSERT INTO auditions (
                        userid, contactid, project_name, role_name, casting_director,
                        agency, audition_date, audition_time, location, medium,
                        status, callback_date, booking_date, self_tape, notes
                    ) VALUES (
                        :userid, :contactid, :project_name, :role_name, :casting_director,
                        :agency, :audition_date, :audition_time, :location, :medium,
                        :status, :callback_date, :booking_date, :self_tape, :notes
                    )",
                    {
                        userid: { value: arguments.userid, cfsqltype: "cf_sql_integer" },
                        contactid: { value: contactId, cfsqltype: "cf_sql_integer", null: contactId eq 0 },
                        project_name: { value: audData.project_name, cfsqltype: "cf_sql_varchar" },
                        role_name: { value: audData.role_name, cfsqltype: "cf_sql_varchar", null: !len(audData.role_name) },
                        casting_director: { value: audData.casting_director, cfsqltype: "cf_sql_varchar", null: !len(audData.casting_director) },
                        agency: { value: audData.agency, cfsqltype: "cf_sql_varchar", null: !len(audData.agency) },
                        audition_date: { value: audData.audition_date, cfsqltype: "cf_sql_date", null: !len(audData.audition_date) },
                        audition_time: { value: audData.audition_time, cfsqltype: "cf_sql_varchar", null: !len(audData.audition_time) },
                        location: { value: audData.location, cfsqltype: "cf_sql_varchar", null: !len(audData.location) },
                        medium: { value: audData.medium, cfsqltype: "cf_sql_varchar", null: !len(audData.medium) },
                        status: { value: len(audData.status) ? audData.status : "scheduled", cfsqltype: "cf_sql_varchar" },
                        callback_date: { value: audData.callback_date, cfsqltype: "cf_sql_date", null: !len(audData.callback_date) },
                        booking_date: { value: audData.booking_date, cfsqltype: "cf_sql_date", null: !len(audData.booking_date) },
                        self_tape: { value: audData.self_tape eq "1" ? 1 : 0, cfsqltype: "cf_sql_integer" },
                        notes: { value: audData.notes, cfsqltype: "cf_sql_longvarchar", null: !len(audData.notes) }
                    },
                    { datasource: application.datasource }
                );
                if (structKeyExists(request, "perfSvcQueryCount")) request.perfSvcQueryCount++;

                // E4b) Write the mapped note to the audition Notes log (keyed by audprojectid)
                //      so it shows in the audition's Notes tab. Previously the note was wrongly
                //      written into projDescription (logline) and charDescription.
                if (len(trim(audData.notes))) {
                    request.svc("NoteService").INSnoteslog_23966(
                        userid = arguments.userid,
                        contactid = val(contactId),
                        noteDetails = audData.notes,
                        isPublic = false,
                        audprojectid = newProjectId,
                        notedetailshtml = audData.notes
                    );
                    if (structKeyExists(request, "perfSvcQueryCount")) request.perfSvcQueryCount++;
                }

                fieldsWritten = qFacts.recordCount;

                // E5) Update import_auditions_rows with the project ID as the primary reference
                //     (links to /app/audition/?audprojectid=X)
                queryExecute(
                    "UPDATE import_auditions_rows
                     SET status = 'imported', created_audition_id = :project_id,
                         imported_at = NOW(), updated_at = NOW()
                     WHERE row_id = :row_id",
                    {
                        row_id: { value: arguments.row_id, cfsqltype: "cf_sql_integer" },
                        project_id: { value: newProjectId, cfsqltype: "cf_sql_integer" }
                    },
                    { datasource: application.datasource }
                );
                if (structKeyExists(request, "perfSvcQueryCount")) request.perfSvcQueryCount++;

                // E6) Record result with undo data (idempotency via UNIQUE(row_id))
                var undoData = serializeJSON({
                    "project_id": newProjectId,
                    "role_id": newRoleId,
                    "event_id": newEventId
                });
                queryExecute(
                    "INSERT INTO import_auditions_row_results (
                        row_id, job_id, action_taken, audition_id, fields_written,
                        undo_available, undo_json, created_at
                    ) VALUES (
                        :row_id, :job_id, 'created', :audition_id, :fields_written,
                        1, :undo_json, NOW()
                    )
                    ON DUPLICATE KEY UPDATE
                        action_taken = 'created', audition_id = :audition_id,
                        fields_written = :fields_written,
                        undo_available = 1, undo_json = :undo_json",
                    {
                        row_id: { value: arguments.row_id, cfsqltype: "cf_sql_integer" },
                        job_id: { value: arguments.job_id, cfsqltype: "cf_sql_integer" },
                        audition_id: { value: newProjectId, cfsqltype: "cf_sql_integer" },
                        fields_written: { value: fieldsWritten, cfsqltype: "cf_sql_integer" },
                        undo_json: { value: undoData, cfsqltype: "cf_sql_longvarchar" }
                    },
                    { datasource: application.datasource }
                );
                if (structKeyExists(request, "perfSvcQueryCount")) request.perfSvcQueryCount++;
            }

            logEvent(job_id = arguments.job_id, userid = arguments.userid, event_type = "row_imported", row_id = arguments.row_id, detail = { event_id: newEventId, project_id: newProjectId, role_id: newRoleId, contactid: contactId, casting_contactid: castingContactId, audSubCatId: audSubCatId, fields_written: fieldsWritten });
            return { "success": true, "action": "created", "audition_id": newEventId };

        } catch (any e) {
            writeLog(file="import_auditions", text="[processRowForImport] ERROR job_id=" & arguments.job_id & " row_id=" & arguments.row_id & " message=" & e.message);
            logEvent(job_id = arguments.job_id, userid = arguments.userid, event_type = "row_import_error", row_id = arguments.row_id, detail = { error: e.message });
            recordRowResult(row_id = arguments.row_id, job_id = arguments.job_id, action_taken = "failed", error_code = "IMPORT_EXCEPTION", error_message = left(e.message, 500));
            try {
                queryExecute(
                    "UPDATE import_auditions_rows SET status = 'failed', import_error = :error, updated_at = NOW() WHERE row_id = :row_id",
                    { row_id: { value: arguments.row_id, cfsqltype: "cf_sql_integer" }, error: { value: left(e.message, 500), cfsqltype: "cf_sql_varchar" } },
                    { datasource: application.datasource }
                );
                if (structKeyExists(request, "perfSvcQueryCount")) request.perfSvcQueryCount++;
            } catch (any updateErr) {}
            return { "success": false, "code": "IMPORT_EXCEPTION", "message": e.message };
        }
    }

    // =============================================================
    // RECORD ROW RESULT (idempotent via UNIQUE(row_id))
    // =============================================================

    private void function recordRowResult(
        required numeric row_id,
        required numeric job_id,
        required string action_taken,
        string error_code = "",
        string error_message = ""
    ) {
        try {
            queryExecute(
                "INSERT INTO import_auditions_row_results (row_id, job_id, action_taken, error_code, error_message, created_at)
                 VALUES (:row_id, :job_id, :action_taken, :error_code, :error_message, NOW())
                 ON DUPLICATE KEY UPDATE action_taken = :action_taken, error_code = :error_code, error_message = :error_message",
                {
                    row_id: { value: arguments.row_id, cfsqltype: "cf_sql_integer" },
                    job_id: { value: arguments.job_id, cfsqltype: "cf_sql_integer" },
                    action_taken: { value: arguments.action_taken, cfsqltype: "cf_sql_varchar" },
                    error_code: { value: arguments.error_code, cfsqltype: "cf_sql_varchar", null: !len(arguments.error_code) },
                    error_message: { value: arguments.error_message, cfsqltype: "cf_sql_varchar", null: !len(arguments.error_message) }
                },
                { datasource: application.datasource }
            );
            if (structKeyExists(request, "perfSvcQueryCount")) request.perfSvcQueryCount++;
        } catch (any e) {
            writeLog(file="import_auditions", text="[recordRowResult] ERROR row_id=" & arguments.row_id & " message=" & e.message);
        }
    }

    // =============================================================
    // UPDATE FINAL COUNTS (after finalize)
    // =============================================================

    private void function updateFinalCounts(required numeric job_id, required struct counts) {
        try {
            queryExecute(
                "UPDATE import_auditions_jobs SET
                    imported_rows = :imported_new,
                    skipped_rows = :skipped,
                    updated_at = NOW()
                 WHERE job_id = :job_id",
                {
                    job_id: { value: arguments.job_id, cfsqltype: "cf_sql_integer" },
                    imported_new: { value: arguments.counts.imported_new, cfsqltype: "cf_sql_integer" },
                    skipped: { value: arguments.counts.skipped_already_imported + arguments.counts.skipped_ignored + arguments.counts.skipped_not_ready, cfsqltype: "cf_sql_integer" }
                },
                { datasource: application.datasource }
            );
            if (structKeyExists(request, "perfSvcQueryCount")) request.perfSvcQueryCount++;
        } catch (any e) {
            writeLog(file="import_auditions", text="[updateFinalCounts] ERROR job_id=" & arguments.job_id & " message=" & e.message);
        }
    }

    // =============================================================
    // GET USER JOB HISTORY
    // =============================================================

    public query function auditionImports(required numeric userid) {
        return queryExecute(
            "SELECT DISTINCT u.uploadid, u.timestamp
             FROM uploads u
             JOIN auditionsimport ai ON ai.uploadid = u.uploadid
             WHERE u.userid = :userid
             ORDER BY u.timestamp DESC",
            {
                userid: { value: arguments.userid, cfsqltype: "cf_sql_integer" }
            },
            { datasource: application.datasource }
        );
        if (structKeyExists(request, "perfSvcQueryCount")) request.perfSvcQueryCount++;
    }

    public query function getUserJobHistory(required numeric userid, numeric limit = 25) {
        return queryExecute(
            "SELECT job_id, source_filename, file_type, status, created_at, finished_at,
                    total_rows, parsed_rows, valid_rows, problem_rows,
                    dupe_rows, skipped_rows, imported_rows, error_message
             FROM import_auditions_jobs
             WHERE userid = :userid
             ORDER BY created_at DESC
             LIMIT :lim",
            {
                userid: { value: arguments.userid, cfsqltype: "cf_sql_integer" },
                lim: { value: arguments.limit, cfsqltype: "cf_sql_integer" }
            },
            { datasource: application.datasource }
        );
        if (structKeyExists(request, "perfSvcQueryCount")) request.perfSvcQueryCount++;
    }

    // =============================================================
    // RESOLVE CATEGORY STRING TO audsubcatid
    // =============================================================
    // Accepts "TV - One Hour", "TV-One Hour", "TV", "Television", "Pilot", etc.
    // Returns 0 if no match; the caller then flags the row (category is required).

    public numeric function resolveCategoryToSubCatId(required string categoryText) {
        // Ticket 2822. Matching ignores case, spacing and punctuation, so "TV - One Hour",
        // "tv-one hour", "TV / One Hour" and a dash that Excel turned into an en dash (or that
        // arrived as an undecodable character) all resolve to the same subcategory.
        //   1. "<category><subcategory>"            -> that subcategory
        //   2. category alone                       -> that category's "Other" subcategory
        //                                              (was: the first subcategory in the list)
        //   3. subcategory alone, if it is unique   -> that subcategory
        // Anything else returns 0 and the row is flagged for the user to choose a category.
        var rawKey = categoryMatchKey(arguments.categoryText);
        if (!len(rawKey)) return 0;

        var qPairs = queryExecute(
            "SELECT c.audcatname, s.audsubcatname, s.audsubcatid
             FROM audcategories c
             INNER JOIN audsubcategories s ON s.audcatid = c.audcatid
             WHERE c.isdeleted = 0 AND s.isdeleted = 0
             ORDER BY s.audsubcatid",
            {},
            { datasource: application.datasource }
        );
        if (structKeyExists(request, "perfSvcQueryCount")) request.perfSvcQueryCount++;

        // Other spellings users type for a category name (match keys, see categoryMatchKey).
        var aliases = {
            "tv": "television,tele",
            "theater": "theatre",
            "musicaltheater": "musicaltheatre,musical",
            "vo": "voiceover,voice",
            "film": "movie,films",
            "commercial": "commercials"
        };

        var otherIdForCategory = 0;
        var subOnlyId = 0;
        var subOnlyHits = 0;

        for (var row in qPairs) {
            var catKey = categoryMatchKey(row.audcatname);
            var subKey = categoryMatchKey(row.audsubcatname);
            var catKeys = catKey;
            if (structKeyExists(aliases, catKey)) catKeys = listAppend(catKeys, aliases[catKey]);

            for (var ck in listToArray(catKeys)) {
                // 1. category + subcategory
                if (rawKey eq (ck & subKey)) return row.audsubcatid;
                // 2. category alone -> remember its "Other" subcategory
                if (rawKey eq ck and subKey eq "other") otherIdForCategory = row.audsubcatid;
            }
            // 3. subcategory alone ("Other" on its own says nothing about the category)
            if (rawKey eq subKey and subKey neq "other") {
                subOnlyHits++;
                subOnlyId = row.audsubcatid;
            }
        }

        if (otherIdForCategory gt 0) return otherIdForCategory;
        if (subOnlyHits eq 1) return subOnlyId;

        // No match, or a subcategory name shared by several categories (e.g. "Regional").
        return 0;
    }

    /**
     * Review message for a row with no usable category: distinguishes "left blank" from
     * "typed something that is not a known category".
     */
    public string function missingCategoryMessage(string typedCategory = "") {
        var typed = trim(arguments.typedCategory);
        if (!len(typed)) return "Audition category is required";
        // Keep only printable ASCII so an undecodable character cannot break the message.
        typed = left(reReplace(typed, "[^ -~]", "?", "all"), 60);
        return "Category '" & typed & "' was not recognised. Choose a category.";
    }

    /**
     * Lower-case letters and digits only. Used to compare category text without regard to
     * case, spacing or punctuation.
     */
    private string function categoryMatchKey(required string text) {
        return reReplace(lcase(trim(arguments.text)), "[^a-z0-9]", "", "all");
    }

    // =============================================================
    // CATEGORY OPTIONS FOR IMPORT
    // =============================================================
    // Returns the 6 categories with their "Other" subcategory ID.
    // Used in the review grid so users can assign a category per row.

    public struct function getCategoryOptions() {
        try {
            var qCats = queryExecute(
                "SELECT a.audcatid, a.audcatname, s.audsubcatid
                 FROM audcategories a
                 INNER JOIN audsubcategories s ON s.audcatid = a.audcatid
                 WHERE a.isdeleted = 0 AND s.audsubcatname = 'Other'
                 ORDER BY a.audcatname",
                {},
                { datasource: application.datasource }
            );
            if (structKeyExists(request, "perfSvcQueryCount")) request.perfSvcQueryCount++;

            var options = [];
            for (var row in qCats) {
                arrayAppend(options, {
                    "audcatid": row.audcatid,
                    "audcatname": row.audcatname,
                    "audsubcatid": row.audsubcatid
                });
            }

            // Ticket 2822: every active subcategory with its parent category, for the linked
            // Category / Subcategory selects. Same relationship the standard audition forms
            // use (audsubcategories.audcatid -> audcategories.audcatid).
            var qSubs = queryExecute(
                "SELECT s.audsubcatid, s.audsubcatname, s.audcatid
                 FROM audsubcategories s
                 INNER JOIN audcategories c ON c.audcatid = s.audcatid
                 WHERE c.isdeleted = 0 AND s.isdeleted = 0
                 ORDER BY c.audcatname, s.audsubcatname",
                {},
                { datasource: application.datasource }
            );
            if (structKeyExists(request, "perfSvcQueryCount")) request.perfSvcQueryCount++;

            var subcategories = [];
            for (var subRow in qSubs) {
                arrayAppend(subcategories, {
                    "audsubcatid": subRow.audsubcatid,
                    "audsubcatname": subRow.audsubcatname,
                    "audcatid": subRow.audcatid
                });
            }

            return ok(data = { "options": options, "subcategories": subcategories });

        } catch (any e) {
            writeLog(file="import_auditions", text="[getCategoryOptions] ERROR: " & e.message);
            return fail(code = "QUERY_ERROR", message = "Failed to load category options: " & e.message);
        }
    }

    /**
     * Ticket 2822: validate a Category / Subcategory selection against the reference tables.
     *   - subcategory given: it must be active, under an active category, and (when a
     *     category is also given) belong to that category.
     *   - category only: it must be active.
     *   - neither: valid (the selection is being cleared).
     * Returns the category the subcategory really belongs to in audcatid.
     */
    public struct function validateCategoryPair(numeric audcatid = 0, numeric audsubcatid = 0) {
        var res = {
            "valid": true, "code": "", "message": "",
            "audcatid": arguments.audcatid gt 0 ? int(arguments.audcatid) : 0,
            "audsubcatid": arguments.audsubcatid gt 0 ? int(arguments.audsubcatid) : 0
        };

        if (res.audsubcatid gt 0) {
            var qSub = queryExecute(
                "SELECT s.audsubcatid, s.audcatid
                 FROM audsubcategories s
                 INNER JOIN audcategories c ON c.audcatid = s.audcatid
                 WHERE s.audsubcatid = :id AND c.isdeleted = 0 AND s.isdeleted = 0",
                { id: { value: res.audsubcatid, cfsqltype: "cf_sql_integer" } },
                { datasource: application.datasource }
            );
            if (structKeyExists(request, "perfSvcQueryCount")) request.perfSvcQueryCount++;
            if (qSub.recordCount eq 0) {
                res.valid = false;
                res.code = "INVALID_SUBCATEGORY";
                res.message = "Invalid subcategory selection";
                return res;
            }
            if (res.audcatid gt 0 and res.audcatid neq qSub.audcatid) {
                res.valid = false;
                res.code = "CATEGORY_MISMATCH";
                res.message = "The subcategory does not belong to the selected category";
                return res;
            }
            res.audcatid = qSub.audcatid;
        } else if (res.audcatid gt 0) {
            var qCat = queryExecute(
                "SELECT c.audcatid FROM audcategories c WHERE c.audcatid = :id AND c.isdeleted = 0",
                { id: { value: res.audcatid, cfsqltype: "cf_sql_integer" } },
                { datasource: application.datasource }
            );
            if (structKeyExists(request, "perfSvcQueryCount")) request.perfSvcQueryCount++;
            if (qCat.recordCount eq 0) {
                res.valid = false;
                res.code = "INVALID_CATEGORY";
                res.message = "Invalid category selection";
            }
        }
        return res;
    }

    /**
     * Review message for a row whose category is chosen but whose subcategory is not.
     */
    public string function missingSubcategoryMessage() {
        return "Subcategory is required";
    }

    /**
     * Current normalized value of one fact on a row ("" when absent).
     */
    private string function getRowFactValue(required numeric row_id, required string field_name) {
        var qFact = queryExecute(
            "SELECT normalized_value FROM import_auditions_facts
             WHERE row_id = :row_id AND field_name = :field_name",
            {
                row_id: { value: arguments.row_id, cfsqltype: "cf_sql_integer" },
                field_name: { value: arguments.field_name, cfsqltype: "cf_sql_varchar" }
            },
            { datasource: application.datasource }
        );
        if (structKeyExists(request, "perfSvcQueryCount")) request.perfSvcQueryCount++;
        if (qFact.recordCount eq 0 or isNull(qFact.normalized_value)) return "";
        return qFact.normalized_value;
    }

    /**
     * Upsert a system-set fact (no source column) as valid. Unique key: row_id + field_name.
     */
    private void function upsertRowFact(required numeric row_id, required string field_name, required string value) {
        queryExecute(
            "INSERT INTO import_auditions_facts (row_id, column_id, field_name, raw_value, normalized_value, is_valid, updated_at)
             VALUES (:row_id, 0, :field_name, :val, :val, 1, NOW())
             ON DUPLICATE KEY UPDATE
                 normalized_value = :val, raw_value = :val, is_valid = 1,
                 validation_code = NULL, validation_message = NULL, updated_at = NOW()",
            {
                row_id: { value: arguments.row_id, cfsqltype: "cf_sql_integer" },
                field_name: { value: arguments.field_name, cfsqltype: "cf_sql_varchar" },
                val: { value: arguments.value, cfsqltype: "cf_sql_varchar" }
            },
            { datasource: application.datasource }
        );
        if (structKeyExists(request, "perfSvcQueryCount")) request.perfSvcQueryCount++;
    }

    /**
     * Bulk-set audsubcatid for all rows in a job that don't already have one.
     */
    public struct function bulkSetCategory(
        required numeric job_id,
        required numeric userid,
        required numeric audsubcatid
    ) {
        try {
            // Verify job ownership
            var jobResult = getJobForUser(arguments.job_id, arguments.userid);
            if (!jobResult.success) return jobResult;

            // Validate audsubcatid is one of the "Other" subcategories
            var qValid = queryExecute(
                "SELECT s.audsubcatid, s.audcatid
                 FROM audsubcategories s
                 INNER JOIN audcategories a ON a.audcatid = s.audcatid
                 WHERE s.audsubcatid = :id AND a.isdeleted = 0 AND s.audsubcatname = 'Other'",
                { id: { value: arguments.audsubcatid, cfsqltype: "cf_sql_integer" } },
                { datasource: application.datasource }
            );
            if (structKeyExists(request, "perfSvcQueryCount")) request.perfSvcQueryCount++;
            if (qValid.recordCount eq 0) {
                return fail(code = "INVALID_CATEGORY", message = "Invalid category selection");
            }

            // Find all rows that lack an audsubcatid fact (or have empty/0 value)
            var qRows = queryExecute(
                "SELECT r.row_id
                 FROM import_auditions_rows r
                 WHERE r.job_id = :job_id AND r.status NOT IN ('imported', 'ignored')
                   AND NOT EXISTS (
                       SELECT 1 FROM import_auditions_facts f
                       WHERE f.row_id = r.row_id AND f.field_name = 'audsubcatid'
                         AND f.normalized_value IS NOT NULL AND f.normalized_value != '' AND f.normalized_value != '0'
                   )",
                { job_id: { value: arguments.job_id, cfsqltype: "cf_sql_integer" } },
                { datasource: application.datasource }
            );
            if (structKeyExists(request, "perfSvcQueryCount")) request.perfSvcQueryCount++;

            var updatedCount = 0;
            for (var row in qRows) {
                // Upsert audsubcatid fact for this row
                queryExecute(
                    "INSERT INTO import_auditions_facts (row_id, column_id, field_name, raw_value, normalized_value, is_valid, updated_at)
                     VALUES (:row_id, 0, 'audsubcatid', :val, :val, 1, NOW())
                     ON DUPLICATE KEY UPDATE
                         normalized_value = :val, raw_value = :val, is_valid = 1,
                         validation_code = NULL, validation_message = NULL, updated_at = NOW()",
                    {
                        row_id: { value: row.row_id, cfsqltype: "cf_sql_integer" },
                        val: { value: arguments.audsubcatid, cfsqltype: "cf_sql_varchar" }
                    },
                    { datasource: application.datasource }
                );
                if (structKeyExists(request, "perfSvcQueryCount")) request.perfSvcQueryCount++;
                // Ticket 2822: keep the row's Category select in step with the subcategory.
                upsertRowFact(row.row_id, "audcatid", qValid.audcatid);

                // Recompute row status: remove audsubcatid error, check remaining errors
                var qErrors = queryExecute(
                    "SELECT COUNT(*) as cnt FROM import_auditions_facts WHERE row_id = :row_id AND is_valid = 0",
                    { row_id: { value: row.row_id, cfsqltype: "cf_sql_integer" } },
                    { datasource: application.datasource }
                );
                if (structKeyExists(request, "perfSvcQueryCount")) request.perfSvcQueryCount++;

                var newStatus = "ready";
                if (qErrors.cnt gt 0) {
                    newStatus = "problem";
                } else {
                    // Check dupes
                    var qDupe = queryExecute(
                        "SELECT dupe_candidates_json FROM import_auditions_rows WHERE row_id = :row_id",
                        { row_id: { value: row.row_id, cfsqltype: "cf_sql_integer" } },
                        { datasource: application.datasource }
                    );
                    if (structKeyExists(request, "perfSvcQueryCount")) request.perfSvcQueryCount++;
                    if (qDupe.recordCount and !isNull(qDupe.dupe_candidates_json) and len(qDupe.dupe_candidates_json)) {
                        try {
                            var dupes = deserializeJSON(qDupe.dupe_candidates_json);
                            if (isArray(dupes) and arrayLen(dupes) gt 0) newStatus = "dupe";
                        } catch (any e) {}
                    }
                }

                queryExecute(
                    "UPDATE import_auditions_rows
                     SET status = :status,
                         error_count = (SELECT COUNT(*) FROM import_auditions_facts WHERE row_id = :row_id AND is_valid = 0),
                         updated_at = NOW()
                     WHERE row_id = :row_id",
                    {
                        row_id: { value: row.row_id, cfsqltype: "cf_sql_integer" },
                        status: { value: newStatus, cfsqltype: "cf_sql_varchar" }
                    },
                    { datasource: application.datasource }
                );
                if (structKeyExists(request, "perfSvcQueryCount")) request.perfSvcQueryCount++;

                updatedCount++;
            }

            updateJobRowCounts(arguments.job_id);

            return ok(
                data = { "updated_count": updatedCount },
                message = updatedCount & " row(s) updated with category"
            );

        } catch (any e) {
            writeLog(file="import_auditions", text="[bulkSetCategory] ERROR job_id=" & arguments.job_id & " message=" & e.message);
            return fail(code = "UPDATE_ERROR", message = "Failed to bulk-set category: " & e.message);
        }
    }

    // =============================================================
    // UNDO IMPORTED ROW
    // =============================================================

    /**
     * Undo a single imported row: delete the created records and reset the row to ready.
     * Wrapped in a transaction for atomicity.
     */
    public struct function undoImportedRow(required numeric row_id, required numeric userid) {
        try {
            // A) Look up row result and verify ownership
            var qResult = queryExecute(
                "SELECT rr.result_id, rr.row_id, rr.job_id, rr.undo_available, rr.undo_json,
                        rr.action_taken, r.status AS row_status
                 FROM import_auditions_row_results rr
                 INNER JOIN import_auditions_rows r ON r.row_id = rr.row_id
                 INNER JOIN import_auditions_jobs j ON j.job_id = rr.job_id
                 WHERE rr.row_id = :row_id AND j.userid = :userid",
                {
                    row_id: { value: arguments.row_id, cfsqltype: "cf_sql_integer" },
                    userid: { value: arguments.userid, cfsqltype: "cf_sql_integer" }
                },
                { datasource: application.datasource }
            );
            if (structKeyExists(request, "perfSvcQueryCount")) request.perfSvcQueryCount++;

            if (qResult.recordCount eq 0) {
                return fail(code = "NOT_FOUND", message = "Row result not found or access denied");
            }

            if (qResult.undo_available neq 1) {
                return fail(code = "UNDO_NOT_AVAILABLE", message = "Undo is not available for this row");
            }

            if (!len(trim(qResult.undo_json))) {
                return fail(code = "NO_UNDO_DATA", message = "No undo data recorded for this row");
            }

            // B) Parse undo JSON
            var undoInfo = {};
            try {
                undoInfo = deserializeJSON(qResult.undo_json);
            } catch (any parseErr) {
                return fail(code = "INVALID_UNDO_DATA", message = "Could not parse undo data");
            }

            var eventId = structKeyExists(undoInfo, "event_id") ? val(undoInfo.event_id) : 0;
            var roleId = structKeyExists(undoInfo, "role_id") ? val(undoInfo.role_id) : 0;
            var projectId = structKeyExists(undoInfo, "project_id") ? val(undoInfo.project_id) : 0;
            var jobId = qResult.job_id;

            writeLog(file="import_auditions", text="[undoImportedRow] START row_id=" & arguments.row_id & " event_id=" & eventId & " role_id=" & roleId & " project_id=" & projectId);

            // C) Delete created records in a transaction (reverse order of creation)
            transaction {
                // C1) Delete event (only if it belongs to this user)
                if (eventId gt 0) {
                    queryExecute(
                        "DELETE FROM events_tbl WHERE eventid = :eventid AND userid = :userid",
                        {
                            eventid: { value: eventId, cfsqltype: "cf_sql_integer" },
                            userid: { value: arguments.userid, cfsqltype: "cf_sql_integer" }
                        },
                        { datasource: application.datasource }
                    );
                    if (structKeyExists(request, "perfSvcQueryCount")) request.perfSvcQueryCount++;
                }

                // C2) Delete role (only if no other events reference it)
                if (roleId gt 0) {
                    var qRoleRefs = queryExecute(
                        "SELECT COUNT(*) as cnt FROM events_tbl WHERE audRoleID = :roleId AND isDeleted = 0",
                        { roleId: { value: roleId, cfsqltype: "cf_sql_integer" } },
                        { datasource: application.datasource }
                    );
                    if (structKeyExists(request, "perfSvcQueryCount")) request.perfSvcQueryCount++;
                    if (qRoleRefs.cnt eq 0) {
                        queryExecute(
                            "DELETE FROM audroles WHERE audroleid = :roleId",
                            { roleId: { value: roleId, cfsqltype: "cf_sql_integer" } },
                            { datasource: application.datasource }
                        );
                        if (structKeyExists(request, "perfSvcQueryCount")) request.perfSvcQueryCount++;
                    }
                }

                // C3) Delete project (only if no other roles reference it)
                if (projectId gt 0) {
                    var qProjRefs = queryExecute(
                        "SELECT COUNT(*) as cnt FROM audroles WHERE audprojectID = :projectId",
                        { projectId: { value: projectId, cfsqltype: "cf_sql_integer" } },
                        { datasource: application.datasource }
                    );
                    if (structKeyExists(request, "perfSvcQueryCount")) request.perfSvcQueryCount++;
                    if (qProjRefs.cnt eq 0) {
                        queryExecute(
                            "DELETE FROM audprojects WHERE audprojectid = :projectId",
                            { projectId: { value: projectId, cfsqltype: "cf_sql_integer" } },
                            { datasource: application.datasource }
                        );
                        if (structKeyExists(request, "perfSvcQueryCount")) request.perfSvcQueryCount++;
                    }
                }

                // C4) Mark undo as used
                queryExecute(
                    "UPDATE import_auditions_row_results
                     SET undo_available = 0, undone_at = NOW()
                     WHERE row_id = :row_id",
                    { row_id: { value: arguments.row_id, cfsqltype: "cf_sql_integer" } },
                    { datasource: application.datasource }
                );
                if (structKeyExists(request, "perfSvcQueryCount")) request.perfSvcQueryCount++;

                // C5) Reset row to ready
                queryExecute(
                    "UPDATE import_auditions_rows
                     SET status = 'ready', user_action = NULL,
                         created_audition_id = NULL, imported_at = NULL,
                         updated_at = NOW()
                     WHERE row_id = :row_id",
                    { row_id: { value: arguments.row_id, cfsqltype: "cf_sql_integer" } },
                    { datasource: application.datasource }
                );
                if (structKeyExists(request, "perfSvcQueryCount")) request.perfSvcQueryCount++;
            }

            // D) Update job counts
            updateJobRowCounts(jobId);

            logEvent(job_id = jobId, userid = arguments.userid, event_type = "row_undone", row_id = arguments.row_id, detail = { event_id: eventId, role_id: roleId, project_id: projectId });
            writeLog(file="import_auditions", text="[undoImportedRow] SUCCESS row_id=" & arguments.row_id);

            // TAO-CAL-01: undo deletes the event; rebuild user ICS.
            if (eventId gt 0) {
                try {
                    request.svc("EventService").fireIcsRegen(arguments.userid);
                } catch (any icsErr) {
                    writeLog(file="ics_service", type="error",
                        text="undoImportedRow ics regen hook fail: userid=" & arguments.userid & " msg=" & left(icsErr.message, 200));
                }
            }

            return ok(data = { "row_id": arguments.row_id }, message = "Import undone successfully. Row returned to ready status.");

        } catch (any e) {
            writeLog(file="import_auditions", text="[undoImportedRow] ERROR row_id=" & arguments.row_id & " message=" & e.message & " detail=" & e.detail);
            return fail(code = "UNDO_ERROR", message = "Failed to undo import: " & e.message);
        }
    }

    // =============================================================
    // BULK UPDATE FIELD
    // =============================================================

    /**
     * Bulk-update a single field for multiple rows.
     * Only allowed for whitelisted field keys.
     */
    public struct function bulkUpdateField(
        required numeric job_id,
        required numeric userid,
        required array row_ids,
        required string field_key,
        required string new_value
    ) {
        try {
            // A) Verify job ownership
            var jobResult = getJobForUser(arguments.job_id, arguments.userid);
            if (!jobResult.success) return jobResult;

            // B) Validate field_key against whitelist
            var allowedFields = "audition_date,location,status,medium,notes,audition_time";
            if (!listFindNoCase(allowedFields, arguments.field_key)) {
                return fail(
                    code = "INVALID_FIELD",
                    message = "Field '" & arguments.field_key & "' is not allowed for bulk editing. Allowed: " & allowedFields
                );
            }

            if (arrayLen(arguments.row_ids) eq 0) {
                return fail(code = "MISSING_PARAMS", message = "No row IDs provided");
            }

            // C) Update each row via updateRowFacts (reuses validation and status recompute)
            var updatedCount = 0;
            var errors = [];
            for (var rid in arguments.row_ids) {
                if (!isNumeric(rid) or val(rid) lte 0) continue;

                var fields = {};
                fields[arguments.field_key] = arguments.new_value;

                var rowResult = updateRowFacts(
                    job_id = arguments.job_id,
                    row_id = val(rid),
                    fields = fields,
                    userid = arguments.userid
                );

                if (rowResult.success) {
                    updatedCount++;
                } else {
                    arrayAppend(errors, { "row_id": val(rid), "message": rowResult.message });
                }
            }

            logEvent(
                job_id = arguments.job_id,
                userid = arguments.userid,
                event_type = "bulk_field_update",
                detail = {
                    field_key: arguments.field_key,
                    row_count: arrayLen(arguments.row_ids),
                    updated: updatedCount,
                    error_count: arrayLen(errors)
                }
            );

            return ok(
                data = { "updated_count": updatedCount, "errors": errors },
                message = updatedCount & " row(s) updated"
            );

        } catch (any e) {
            writeLog(file="import_auditions", text="[bulkUpdateField] ERROR job_id=" & arguments.job_id & " message=" & e.message);
            return fail(code = "UPDATE_ERROR", message = "Failed to bulk-update field: " & e.message);
        }
    }

}

/**
 * DateValidationService - strict yyyy-MM-dd date input validation.
 *
 * Ticket 2832: isDate() accepted "20266-12-08" from the Add Audition form; MySQL then rejected
 * it for audprojects.audprojectdate and the user got an application exception. Browser date
 * inputs (Chrome) allow five- and six-digit years, so the server must check the format itself.
 *
 * Rules: exactly four-digit year, two-digit month, two-digit day; the date must exist on the
 * calendar; the year must be between MIN_YEAR and MAX_YEAR. Blank is reported separately so
 * each caller keeps its own rule for whether a blank date is allowed.
 */
component output="false" {

    variables.MIN_YEAR = 1900;
    variables.MAX_YEAR = 2099;

    /**
     * Returns { valid, blank, value, message }.
     *   valid   - true for a real date in range, or for blank when allowBlank is true
     *   blank   - true when the input is empty or whitespace
     *   value   - the date as a "yyyy-mm-dd" string when valid and not blank, else ""
     *   message - user-facing reason when not valid
     */
    public struct function checkIsoDate(any input = "", boolean allowBlank = true) {
        var s = isSimpleValue(arguments.input) ? trim(toString(arguments.input)) : "";
        var result = { valid: false, blank: false, value: "", message: "" };
        var parts = [];
        var y = 0;
        var m = 0;
        var d = 0;

        if (NOT len(s)) {
            result.blank = true;
            result.valid = arguments.allowBlank;
            result.message = arguments.allowBlank ? "" : "This date is required.";
            return result;
        }
        if (NOT reFind("^[0-9]{4}-[0-9]{2}-[0-9]{2}$", s)) {
            result.message = "Enter the date as YYYY-MM-DD with a four-digit year.";
            return result;
        }
        parts = listToArray(s, "-");
        y = val(parts[1]);
        m = val(parts[2]);
        d = val(parts[3]);
        if (y LT variables.MIN_YEAR OR y GT variables.MAX_YEAR) {
            result.message = "The year must be between " & variables.MIN_YEAR & " and " & variables.MAX_YEAR & ".";
            return result;
        }
        if (m LT 1 OR m GT 12 OR d LT 1 OR d GT daysInMonth(createDate(y, m, 1))) {
            result.message = "That date does not exist on the calendar.";
            return result;
        }
        result.valid = true;
        result.value = s;
        return result;
    }

    public boolean function isIsoDate(any input = "") {
        var r = checkIsoDate(arguments.input, false);
        return r.valid;
    }
}

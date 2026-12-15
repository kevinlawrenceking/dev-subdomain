/**
 * XlsxWriterService - writes a query to an .xlsx workbook without cfspreadsheet.
 *
 * Tickets 2828 / 2829 / 2830 / 2831: on the shared ColdFusion server, cfspreadsheet
 * action="write" fails inside Apache POI with
 *   NoSuchMethodError ZipArchiveOutputStream.putArchiveEntry
 * (a commons-compress version conflict), so every contact export since 2026-08-13 failed.
 * Server libraries are out of scope, so this writer builds the Office Open XML parts itself
 * and zips them with java.util.zip from the JDK, the same approach as the POI-free reader
 * readXlsxNative in ajax/importv3/parse.cfm.
 *
 * Cell rules:
 *   - Row 1 is the query's column names, in select order, bold.
 *   - Integer / decimal columns with a numeric value are number cells.
 *   - DATE / DATETIME / TIMESTAMP columns are real Excel dates (yyyy-mm-dd).
 *   - Everything else is an inline string. A value starting with = + - @ is stored as
 *     literal text: this writer never emits a formula element, so nothing is evaluated.
 *   - Empty values produce no cell.
 *   - Characters XML 1.0 cannot carry (control characters other than tab, CR, LF) are
 *     dropped, and text is cut at Excel's 32767 character cell limit, so the file always opens.
 */
component output="false" {

    variables.CELL_MAX = 32767;
    variables.NUMERIC_TYPES = "INTEGER,INT,BIGINT,SMALLINT,TINYINT,MEDIUMINT,DECIMAL,NUMERIC,DOUBLE,FLOAT,REAL";
    variables.DATE_TYPES = "DATE,DATETIME,TIMESTAMP";
    variables.STYLE_HEADER = 1;
    variables.STYLE_DATE = 2;

    /**
     * Write the query to path as a one-sheet workbook. Overwrites an existing file.
     */
    public void function writeQuery(required query data, required string path, string sheetName = "Sheet1") {
        var parts = staticParts();
        arrayAppend(parts, { name: "xl/workbook.xml", xml: workbookXml(safeSheetName(arguments.sheetName)) });
        arrayAppend(parts, { name: "xl/worksheets/sheet1.xml", xml: sheetXml(arguments.data) });
        zipParts(parts, arguments.path);
    }

    /**
     * Fixed package parts. Kept as literals so tests can assemble the same package.
     */
    public array function staticParts() {
        return [
            { name: "[Content_Types].xml", xml: '<?xml version="1.0" encoding="UTF-8" standalone="yes"?><Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types"><Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/><Default Extension="xml" ContentType="application/xml"/><Override PartName="/xl/workbook.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.sheet.main+xml"/><Override PartName="/xl/worksheets/sheet1.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.worksheet+xml"/><Override PartName="/xl/styles.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.styles+xml"/></Types>' },
            { name: "_rels/.rels", xml: '<?xml version="1.0" encoding="UTF-8" standalone="yes"?><Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="xl/workbook.xml"/></Relationships>' },
            { name: "xl/_rels/workbook.xml.rels", xml: '<?xml version="1.0" encoding="UTF-8" standalone="yes"?><Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/worksheet" Target="worksheets/sheet1.xml"/><Relationship Id="rId2" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/styles" Target="styles.xml"/></Relationships>' },
            { name: "xl/styles.xml", xml: '<?xml version="1.0" encoding="UTF-8" standalone="yes"?><styleSheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main"><numFmts count="1"><numFmt numFmtId="164" formatCode="yyyy\-mm\-dd"/></numFmts><fonts count="2"><font><sz val="11"/><name val="Calibri"/><family val="2"/></font><font><b/><sz val="11"/><name val="Calibri"/><family val="2"/></font></fonts><fills count="2"><fill><patternFill patternType="none"/></fill><fill><patternFill patternType="gray125"/></fill></fills><borders count="1"><border><left/><right/><top/><bottom/><diagonal/></border></borders><cellStyleXfs count="1"><xf numFmtId="0" fontId="0" fillId="0" borderId="0"/></cellStyleXfs><cellXfs count="3"><xf numFmtId="0" fontId="0" fillId="0" borderId="0" xfId="0"/><xf numFmtId="0" fontId="1" fillId="0" borderId="0" xfId="0" applyFont="1"/><xf numFmtId="164" fontId="0" fillId="0" borderId="0" xfId="0" applyNumberFormat="1"/></cellXfs><cellStyles count="1"><cellStyle name="Normal" xfId="0" builtinId="0"/></cellStyles></styleSheet>' }
        ];
    }

    public string function workbookXml(required string sheetName) {
        return '<?xml version="1.0" encoding="UTF-8" standalone="yes"?><workbook xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships"><sheets><sheet name="' & xmlText(arguments.sheetName) & '" sheetId="1" r:id="rId1"/></sheets></workbook>';
    }

    public string function sheetXml(required query data) {
        var meta = getMetadata(arguments.data);
        var cols = [];
        var kinds = [];
        var sb = createObject("java", "java.lang.StringBuilder").init();
        var c = 0;
        var r = 0;
        var rowNum = 1;

        for (c = 1; c <= arrayLen(meta); c++) {
            arrayAppend(cols, meta[c].name);
            arrayAppend(kinds, columnKind(structKeyExists(meta[c], "typeName") ? meta[c].typeName : ""));
        }

        sb.append('<?xml version="1.0" encoding="UTF-8" standalone="yes"?><worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">');
        sb.append(colsXml(arguments.data, cols, kinds));
        sb.append('<sheetData>');

        sb.append('<row r="1">');
        for (c = 1; c <= arrayLen(cols); c++) {
            sb.append(stringCell(columnLetter(c) & "1", cols[c], variables.STYLE_HEADER));
        }
        sb.append('</row>');

        for (r = 1; r <= arguments.data.recordCount; r++) {
            rowNum = r + 1;
            sb.append('<row r="' & rowNum & '">');
            for (c = 1; c <= arrayLen(cols); c++) {
                sb.append(cellXml(columnLetter(c) & rowNum, arguments.data[cols[c]][r], kinds[c]));
            }
            sb.append('</row>');
        }

        sb.append('</sheetData></worksheet>');
        return sb.toString();
    }

    /**
     * Column widths sized to the longest header or value (dates are 10 characters), 10 to 60
     * characters wide, so dates do not show as ##### and text is readable on open.
     */
    public string function colsXml(required query data, required array cols, required array kinds) {
        var out = "<cols>";
        var c = 0;
        var r = 0;
        var widest = 0;
        var v = "";
        for (c = 1; c <= arrayLen(arguments.cols); c++) {
            widest = len(arguments.cols[c]);
            if (arguments.kinds[c] EQ "date") {
                widest = max(widest, 10);
            } else {
                for (r = 1; r <= arguments.data.recordCount; r++) {
                    v = arguments.data[arguments.cols[c]][r];
                    if (isSimpleValue(v)) widest = max(widest, len(listFirst(v, chr(10))));
                }
            }
            out &= '<col min="' & c & '" max="' & c & '" width="' & min(max(widest + 2, 10), 60) & '" customWidth="1"/>';
        }
        return out & "</cols>";
    }

    public string function cellXml(required string ref, any value = "", string kind = "string") {
        var v = isNull(arguments.value) ? "" : arguments.value;
        if (isSimpleValue(v) AND NOT len(v)) {
            return "";
        }
        if (arguments.kind EQ "number" AND isNumeric(v)) {
            return '<c r="' & arguments.ref & '"><v>' & trim(v) & '</v></c>';
        }
        if (arguments.kind EQ "date" AND isDate(v)) {
            return '<c r="' & arguments.ref & '" s="' & variables.STYLE_DATE & '"><v>' & excelSerial(v) & '</v></c>';
        }
        return stringCell(arguments.ref, toString(v), 0);
    }

    public string function stringCell(required string ref, required string text, numeric style = 0) {
        var styleAttr = arguments.style GT 0 ? ' s="' & arguments.style & '"' : "";
        return '<c r="' & arguments.ref & '" t="inlineStr"' & styleAttr & '><is><t xml:space="preserve">' & xmlText(arguments.text) & '</t></is></c>';
    }

    /** Escape for XML text and attributes; drop characters XML 1.0 cannot carry. */
    public string function xmlText(required string text) {
        var s = javaCast("string", arguments.text).replaceAll("[\x00-\x08\x0B\x0C\x0E-\x1F\uFFFE\uFFFF]", "");
        if (len(s) GT variables.CELL_MAX) {
            s = left(s, variables.CELL_MAX);
        }
        s = replace(s, "&", "&amp;", "all");
        s = replace(s, "<", "&lt;", "all");
        s = replace(s, ">", "&gt;", "all");
        s = replace(s, '"', "&quot;", "all");
        return s;
    }

    /** 1 -> A, 26 -> Z, 27 -> AA. */
    public string function columnLetter(required numeric index) {
        var n = int(arguments.index);
        var out = "";
        var m = 0;
        while (n GT 0) {
            m = (n - 1) MOD 26;
            out = chr(65 + m) & out;
            n = int((n - 1 - m) / 26);
        }
        return out;
    }

    /** Days since 1899-12-30 (Excel 1900 date system), with the time as a fraction. */
    public string function excelSerial(required date value) {
        var d = arguments.value;
        var days = dateDiff("d", createDate(1899, 12, 30), createDate(year(d), month(d), day(d)));
        var secs = hour(d) * 3600 + minute(d) * 60 + second(d);
        if (secs EQ 0) {
            return toString(days);
        }
        return toString(days + secs / 86400);
    }

    public string function columnKind(required string typeName) {
        var t = uCase(listFirst(trim(arguments.typeName), " ("));
        if (listFindNoCase(variables.NUMERIC_TYPES, t)) return "number";
        if (listFindNoCase(variables.DATE_TYPES, t)) return "date";
        return "string";
    }

    /** Excel sheet names: 1-31 characters, none of : \ / ? * [ ] */
    public string function safeSheetName(required string name) {
        var s = trim(reReplace(arguments.name, "[:\\/?*\[\]]", " ", "all"));
        if (NOT len(s)) s = "Sheet1";
        return left(s, 31);
    }

    private void function zipParts(required array parts, required string path) {
        var fos = createObject("java", "java.io.FileOutputStream").init(javaCast("string", arguments.path));
        var zos = createObject("java", "java.util.zip.ZipOutputStream").init(fos);
        var i = 0;
        try {
            for (i = 1; i <= arrayLen(arguments.parts); i++) {
                zos.putNextEntry(createObject("java", "java.util.zip.ZipEntry").init(javaCast("string", arguments.parts[i].name)));
                zos.write(charsetDecode(arguments.parts[i].xml, "utf-8"));
                zos.closeEntry();
            }
        } finally {
            zos.close();
        }
    }
}

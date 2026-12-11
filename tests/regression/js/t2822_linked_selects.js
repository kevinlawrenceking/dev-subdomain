/**
 * Ticket 2822: drives the real app/assets/js/audition-import.js in jsdom with the repo's
 * jQuery and (in "plugin" mode) the repo's jquery.chained.js. All AJAX is stubbed.
 *
 *   node t2822_linked_selects.js <repo-root> plugin|fallback
 *
 * Needs jsdom on NODE_PATH. Prints one JSON line: {"ok":true,"checks":N} or {"ok":false,"error":"..."}.
 */
'use strict';
var fs = require('fs');
var path = require('path');
var JSDOM = require('jsdom').JSDOM;

var repo = process.argv[2];
var mode = process.argv[3] || 'plugin';
var read = function (rel) { return fs.readFileSync(path.join(repo, rel), 'utf8'); };

// Reference data: ids are made up, the shape is what categories.cfm returns.
var CATS = [
    { audcatid: 1, audcatname: 'Film', audsubcatid: 6 },
    { audcatid: 2, audcatname: 'TV', audsubcatid: 11 },
    { audcatid: 3, audcatname: 'Theater', audsubcatid: 21 }
];
var SUBS = [
    { audsubcatid: 1, audsubcatname: 'Indie Feature', audcatid: 1 },
    { audsubcatid: 3, audsubcatname: 'Short', audcatid: 1 },
    { audsubcatid: 6, audsubcatname: 'Other', audcatid: 1 },
    { audsubcatid: 7, audsubcatname: 'One Hour', audcatid: 2 },
    { audsubcatid: 9, audsubcatname: 'Pilot', audcatid: 2 },
    { audsubcatid: 11, audsubcatname: 'Other', audcatid: 2 },
    { audsubcatid: 15, audsubcatname: 'Regional', audcatid: 3 },
    { audsubcatid: 21, audsubcatname: 'Other', audcatid: 3 }
];
function row(id, status, data) {
    data.project_name = 'Project ' + id;
    return { row_id: id, row_num: id, status: status, data: data, validation: {}, errors: [], duplicates: [] };
}
var ROWS = [
    row(101, 'ready', { audsubcatid: '7', category: 'TV - One Hour' }),   // imported subcategory
    row(102, 'ready', { audsubcatid: '6', audcatid: '1' }),               // Film / Other
    row(103, 'problem', {}),                                              // nothing yet
    row(104, 'problem', { audcatid: '1', audsubcatid: '' }),              // category chosen, subcategory pending
    row(105, 'imported', { audsubcatid: '9' }),                           // read only
    row(106, 'problem', { audsubcatid: '9999' })                          // unknown subcategory id
];

var html = '<!DOCTYPE html><html><body>' +
    '<input type="hidden" id="job-id" value="55"><input type="hidden" id="job-status" value="reviewing">' +
    '<input type="hidden" id="csrf-token" value="tok">' +
    '<table><tbody id="review-tbody"></tbody></table>' +
    '<div id="edit-modal"><div id="edit-modal-body"></div><button id="edit-save"></button></div>' +
    '</body></html>';

var dom = new JSDOM(html, { runScripts: 'outside-only', pretendToBeVisual: true });
var win = dom.window;
win.console = { log: function () {}, error: function () {}, warn: function () {} };
win.bootstrap = { Modal: function () { this.show = function () {}; this.hide = function () {}; } };
win.bootstrap.Modal.getInstance = function () { return null; };
win.eval(read('app/assets/js/jquery-3.6.0.min.js'));
if (mode === 'plugin') win.eval(read('app/assets/js/jquery.chained.js'));
var $ = win.jQuery;

var posts = [];
var rowsLoads = 0;
var scriptLoads = 0;
$.ajax = function (opts) {
    var url = opts.url || '';
    var res = { success: true, data: {} };
    if (opts.dataType === 'script') { scriptLoads++; res = null; }       // plugin load: not delivered in fallback mode
    else if (url.indexOf('categories.cfm') > -1) res = { success: true, data: { options: CATS, subcategories: SUBS } };
    else if (url.indexOf('stats_only=1') > -1) res = { success: true, data: { stats: { total: ROWS.length } } };
    else if (url.indexOf('rows.cfm') > -1) { rowsLoads++; res = { success: true, data: { rows: ROWS, total: ROWS.length, page: 1, total_pages: 1 } }; }
    else if (url.indexOf('row.cfm') > -1) res = { success: true, data: { row: ROWS[0] } };
    else if (url.indexOf('fact_update.cfm') > -1) {
        posts.push(JSON.parse(opts.data));
        res = { success: true, data: { row: { status: 'problem' } } };
    }
    if (res && opts.success) win.setTimeout(function () { opts.success(res); }, 0);
    var chain = { fail: function () { return chain; }, done: function () { return chain; }, always: function () { return chain; } };
    return chain;
};

win.eval(read('app/assets/js/audition-import.js'));

var checks = 0;
function eq(actual, expected, what) {
    checks++;
    if (JSON.stringify(actual) !== JSON.stringify(expected)) {
        throw new Error(what + ': expected ' + JSON.stringify(expected) + ' got ' + JSON.stringify(actual));
    }
}
function cat(id) { return $('#review-tbody tr[data-row-id="' + id + '"] .row-category-select'); }
function sub(id) { return $('#review-tbody tr[data-row-id="' + id + '"] .row-subcategory-select'); }
function subOptions($s) { return $s.find('option').map(function () { return this.value; }).get(); }
function wait(ms) { return new Promise(function (resolve) { win.setTimeout(resolve, ms); }); }

(async function () {
    await wait(60);

    eq(!!$.fn.chained, mode === 'plugin', 'chained plugin presence for mode ' + mode);
    eq(scriptLoads, mode === 'plugin' ? 0 : 1, 'plugin is requested only when missing');

    // Requirement 3 + 10: each row is preselected from its own stored values.
    eq([cat(101).val(), sub(101).val()], ['2', '7'], 'row 101 preselects TV / One Hour from the imported subcategory');
    eq(subOptions(sub(101)), ['', '7', '9', '11'], 'row 101 lists only TV subcategories');
    eq([cat(102).val(), sub(102).val()], ['1', '6'], 'row 102 preselects Film / Other');
    eq(subOptions(sub(102)), ['', '1', '3', '6'], 'row 102 lists only Film subcategories');
    eq([cat(103).val(), sub(103).val() || ''], ['', ''], 'row 103 has nothing selected');
    eq(subOptions(sub(103)), [''], 'row 103 offers no subcategory until a category is chosen');
    eq(sub(103).prop('disabled'), true, 'row 103 subcategory disabled without a category');
    eq([cat(104).val(), sub(104).val()], ['1', ''], 'row 104 keeps its category while the subcategory is pending');
    eq(subOptions(sub(104)), ['', '1', '3', '6'], 'row 104 lists Film subcategories');
    eq(sub(104).hasClass('is-invalid'), true, 'row 104 flags the missing subcategory');
    eq(cat(105).length + sub(105).length, 0, 'imported row 105 has no selects');
    eq($('#review-tbody tr[data-row-id="105"] td').eq(6).text() + '/' + $('#review-tbody tr[data-row-id="105"] td').eq(7).text(),
        'TV/Pilot', 'imported row 105 shows category and subcategory as text');
    eq([cat(106).val(), sub(106).val() || ''], ['', ''], 'row 106 drops an unknown subcategory id');
    eq(posts.length, 0, 'drawing the grid saves nothing');

    // Requirement 2 + 4: changing the category refreshes and clears the subcategory.
    var loadsBefore = rowsLoads;
    cat(101).val('1').trigger('change');
    eq(subOptions(sub(101)), ['', '1', '3', '6'], 'row 101 subcategories refreshed to Film');
    eq(sub(101).val(), '', 'row 101 incompatible subcategory cleared');
    eq([cat(102).val(), sub(102).val(), cat(104).val()], ['1', '6', '1'], 'other rows are untouched');
    await wait(30);
    eq(posts.length, 1, 'category change saved once');
    eq(posts[0].row_id, 101, 'save targets row 101');
    eq(posts[0].fields, { audcatid: '1', audsubcatid: '' }, 'save sends the category with a cleared subcategory');
    eq(rowsLoads, loadsBefore, 'grid is not reloaded while the subcategory is pending');
    eq(sub(101).hasClass('is-invalid'), true, 'row 101 flags the missing subcategory');
    eq($('#review-tbody tr[data-row-id="101"] .status-badge').text(), 'problem', 'row 101 badge follows the server status');
    eq([cat(101).prop('disabled'), sub(101).prop('disabled')], [false, false], 'row 101 selects are editable again');

    // Requirement 1 + 7: choosing the subcategory saves the pair.
    sub(101).val('3').trigger('change');
    await wait(30);
    eq(posts.length, 2, 'subcategory change saved once');
    eq(posts[1].fields, { audcatid: '1', audsubcatid: '3' }, 'save sends the compatible pair');
    eq(rowsLoads, loadsBefore + 1, 'grid reloads after a complete selection');

    // Clearing the category empties the subcategory list.
    cat(102).val('').trigger('change');
    await wait(30);
    eq(subOptions(sub(102)), [''], 'row 102 subcategory list emptied');
    eq(posts[2].fields, { audcatid: '', audsubcatid: '' }, 'clearing the category clears both');

    // Edit modal uses the same linked pair.
    posts.length = 0;
    $('#review-tbody tr[data-row-id="101"] .btn-edit').trigger('click');
    await wait(30);
    eq([$('#edit-audcatid').val(), $('#edit-audsubcatid').val()], ['2', '7'], 'edit modal preselects TV / One Hour');
    eq($('#edit-audcatid').attr('name') + ',' + $('#edit-audsubcatid').attr('name'), 'audcatid,audsubcatid', 'edit modal field names');
    $('#edit-audcatid').val('3').trigger('change');
    eq(subOptions($('#edit-audsubcatid')), ['', '15', '21'], 'edit modal subcategories refreshed to Theater');
    eq($('#edit-audsubcatid').val(), '', 'edit modal incompatible subcategory cleared');
    $('#edit-audsubcatid').val('15');
    $('#edit-save').trigger('click');
    await wait(30);
    eq(posts.length, 1, 'edit modal saved once');
    eq([posts[0].fields.audcatid, posts[0].fields.audsubcatid], ['3', '15'], 'edit modal sends both selections');

    process.stdout.write(JSON.stringify({ ok: true, mode: mode, checks: checks }) + '\n');
})().catch(function (e) {
    process.stdout.write(JSON.stringify({ ok: false, mode: mode, error: String(e && e.message || e) }) + '\n');
    process.exit(1);
});

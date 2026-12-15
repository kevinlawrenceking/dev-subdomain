<!---
TAO Relationship System - Contacts Management Interface
Purpose: Main interface for managing contacts and relationships across all system categories
System Integration: Interacts with contacts tables (contacts_ss, contacts_ss_target, contacts_ss_followup, contacts_ss_maint)
Components: Displays tabbed interface for All, Targeted, Follow-Up, and Maintenance relationship lists
Tables: contactdetails, contactitems, contactsimport, tags_user, fusystemusers
--->

<!--- Parameter Definitions for UI State Management --->
<cfparam name="contact_expand" default="true" />
<cfparam name="target_expand" default="false" />
<cfparam name="followup_expand" default="false" />
<cfparam name="maintenance_expand" default="false" />
<cfparam name="all_expand" default="false" />

<!--- Parameter Definitions for Filter and Search --->
<cfparam name="bytag" default="" />
<cfparam name="byimport" default="" />
<cfparam name="contactcheckvisible" default="false" />

<!--- Parameter Definitions for Bulk Operations --->
<cfparam name="a" default="0" />
<cfparam name="d" default="0" />
<cfparam name="s" default="0" />
<cfparam name="pgaction" default="view" />

<!--- Gallery/Table view toggle --->
<cfparam name="view" default="tbl" />
<cfparam name="ctab" default="all" />
<cfparam name="page" default="1" />
<cfparam name="pageSize" default="12" />
<cfparam name="gallerysearch" default="" />
<cfinclude template="/include/contact_namesort.cfm" />

<!--- Session State Management --->
<cfif NOT isDefined('session.pgaction')>
    <cfset session.pgaction = "view">
</cfif>

<!--- Include Required Queries --->
<cfinclude template="/include/qry/lastupdates.cfm" />

<!--- Gallery pagination CSS (matches auditions page styling) --->
<cfif view eq "glry">
<style>
    .pagination-rounded .page-link {
        border-radius: 6px;
        margin: 0;
        border: 1px solid #dee2e6;
        color: #495057;
        font-weight: 500;
        transition: all 0.2s ease;
        padding: 8px 12px;
        font-size: 14px;
        min-width: 38px;
        text-align: center;
        background: #ffffff;
    }
    .pagination-rounded .page-item.active .page-link {
        background-color: #495057;
        border-color: #495057;
        color: white;
        font-weight: 600;
    }
    .pagination-rounded .page-link:hover:not(.disabled) {
        background-color: #f8f9fa;
        border-color: #adb5bd;
        color: #212529;
    }
    .pagination-rounded .page-item.disabled .page-link {
        color: #adb5bd;
        background-color: #ffffff;
        border-color: #dee2e6;
    }
    .gallery-info-compact {
        border-bottom: 1px solid #f1f3f4;
        padding-bottom: 8px;
    }
    .tao-card-row .col {
        animation: fadeInUp 0.6s ease-out;
    }
    @keyframes fadeInUp {
        from { opacity: 0; transform: translateY(30px); }
        to { opacity: 1; transform: translateY(0); }
    }
    .pagination-sm .page-link {
        padding: 4px 8px;
        font-size: 12px;
        border-radius: 4px;
        margin: 0 1px;
    }
</style>
</cfif>

<!--- JavaScript for Remote Modal Functionality --->
<script>
    $(document).ready(function() {
        $("#remoteAddName").on("show.bs.modal", function(event) {
            $(this).find(".modal-body").load("/include/remoteAddName.cfm");
        });
    });
</script>

<!--- Add Relationship Modal --->
<div id="remoteAddName" class="modal fade" tabindex="-1" role="dialog">
    <div class="modal-dialog">
        <div class="modal-content">
            <div class="modal-header">
                <h4 class="modal-title">Add A Relationship</h4>
                <button type="button" class="close" data-bs-dismiss="modal">
                    <i class="mdi mdi-close-thick"></i>
                </button>
            </div>
            <div class="modal-body">
                <!--- Content loaded dynamically --->
            </div>
        </div>
    </div>
</div>

<!--- Bulk Operations Modal and Script Logic --->
<cfif session.pgaction is "bulk">
    <cfset session.pgaction = "view" />
    
    <!--- JavaScript for Bulk Operations Modal --->
    <script>
        $(document).ready(function() {
            $("#bulkModal").modal('show');
        });
    </script>

    <!--- JavaScript for Bulk Selection Management --->
    <script>
        var table = $("#contacts_ss");
        var btn = $('#btnSelectedRows');

        function enableBtn() {
            btn.prop("disabled", table.find("input:checked").length === 0);
        }

        table.on("change", "input", enableBtn);
        enableBtn();
    </script>

    <!--- Bulk Update Results Modal --->
    <div id="bulkModal" class="modal fade">
        <div class="modal-dialog">
            <div class="modal-content">
                <div class="modal-header">
                    <h5 class="modal-title">Selected Updated Summary</h5>
                    <button type="button" class="close" data-bs-dismiss="modal">
                        <i class="mdi mdi-close-thick"></i>
                    </button>
                </div>
                <div class="modal-body">
                    <cfif a is not "0">
                        <p>
                            <cfoutput>#a# #bt#<cfif a is not "1">s</cfif> added.</cfoutput>
                        </p>
                    </cfif>
                    <cfif d is not "0">
                        <p>
                            <cfoutput>#d# #bt#<cfif d is not "1">s</cfif> removed.</cfoutput>
                        </p>
                    </cfif>
                    <cfif s is not "0">
                        <p>
                            <cfoutput>#s# relationship<cfif s is not "1">s</cfif> skipped.</cfoutput>
                        </p>
                    </cfif>
                    <div class="form-group text-center col-md-12">
                        <a href="/app/contacts/">
                            <button class="btn btn-primary btn-sm waves-effect waves-light" type="button" style="background-color: #406e8e; border: #406e8e;">
                                Continue
                            </button>
                        </a>
                    </div>
                </div>
            </div>
        </div>
    </div>
<cfelse>
    <!--- Hide Bulk Modal if not in bulk mode --->
    <script>
        $(document).ready(function() {
            $("#bulkModal").modal('hide');
        });
    </script>
</cfif>

<!--- Main Container and Filter Display --->
<div class="row">
    <div class="col-lg-12">
        <div class="card mb-3">
            <div class="card-body">
                <!--- Filter Badge Display --->
                <cfif bytag is not "">
                    <cfoutput>
                        <div class="container">
                            <cfset bytag = "#bytag#">
                            <a href="/app/contacts/">
                                <span class="badge badge-blue">#bytag# X</span>
                            </a>
                        </div>
                    </cfoutput>
                </cfif>
                
                <cfif byimport is not "">
                    <cfoutput>
                        <div class="container">
                            <cfset byimport = "#byimport#">
                            <a href="/app/contacts/">
                                <span class="badge badge-blue">Import ###byimport# X</span>
                            </a>
                        </div>
                    </cfoutput>
                </cfif>

                <!--- Action + View Toggle Buttons --->
                <div class="d-flex justify-content-end align-items-center mb-2">
                    <cfoutput>
                        <cfset tbl_btn = (view eq "tbl") ? "btn-secondary" : "btn-outline-secondary" />
                        <cfset glry_btn = (view eq "glry") ? "btn-secondary" : "btn-outline-secondary" />
                        <a href="/app/contacts/?view=tbl<cfif bytag neq ''>&bytag=#urlEncodedFormat(bytag)#</cfif><cfif byimport neq ''>&byimport=#urlEncodedFormat(byimport)#</cfif>" class="btn btn-xs #tbl_btn# waves-effect waves-light" title="Table View">
                            <i class="mdi mdi-menu fa-2x"></i>
                        </a>
                        &nbsp;
                        <a href="/app/contacts/?view=glry<cfif bytag neq ''>&bytag=#urlEncodedFormat(bytag)#</cfif><cfif byimport neq ''>&byimport=#urlEncodedFormat(byimport)#</cfif>" class="btn btn-xs #glry_btn# waves-effect waves-light" title="Gallery View">
                            <i class="mdi mdi-drag fa-2x"></i>
                        </a>
                        <!--- Ticket 2823: sort names by first name (full name as typed) or by last name.
                              Applies to the table and the gallery; kept in the session. --->
                        <cfset nameSortParams = "view=" & urlEncodedFormat(view) />
                        <cfif view eq "glry" AND ctab neq "all"><cfset nameSortParams = nameSortParams & "&ctab=" & urlEncodedFormat(ctab) /></cfif>
                        <cfif bytag neq ""><cfset nameSortParams = nameSortParams & "&bytag=" & urlEncodedFormat(bytag) /></cfif>
                        <cfif byimport neq ""><cfset nameSortParams = nameSortParams & "&byimport=" & urlEncodedFormat(byimport) /></cfif>
                        <cfif view eq "glry" AND len(trim(gallerysearch))><cfset nameSortParams = nameSortParams & "&gallerysearch=" & urlEncodedFormat(gallerysearch) /></cfif>
                        <cfset firstsort_btn = (namesort eq "first") ? "btn-secondary" : "btn-outline-secondary" />
                        <cfset lastsort_btn = (namesort eq "last") ? "btn-secondary" : "btn-outline-secondary" />
                        <div class="btn-group btn-group-sm ms-2" role="group" aria-label="Sort names by">
                            <span class="btn btn-sm btn-light disabled" aria-hidden="true">Sort by</span>
                            <a href="/app/contacts/?#nameSortParams#&namesort=first" class="btn btn-sm #firstsort_btn#" title="Sort by full name" <cfif namesort eq "first">aria-current="true"</cfif>>First name</a>
                            <a href="/app/contacts/?#nameSortParams#&namesort=last" class="btn btn-sm #lastsort_btn#" title="Sort by last name" <cfif namesort eq "last">aria-current="true"</cfif>>Last name</a>
                        </div>
                    </cfoutput>
                    <!--- Find/merge duplicate contacts (self-contained page at /app/contact-duplicates/) --->
                    <a href="/app/contact-duplicates/" class="btn btn-sm btn-outline-primary waves-effect waves-light ms-2" title="Find and merge duplicate contacts">
                        <i class="mdi mdi-account-multiple-check"></i> Find Duplicates
                    </a>
                </div>

                <!--- Tabbed Interface for Contact Lists --->
                <div class="container responsive-tabs">
                    <cfif view eq "tbl">
                        <!--- TABLE VIEW: Bootstrap tabs with DataTables --->
                        <ul class="nav nav-pills navtab-bg nav-justified p-1" role="tablist">
                            <li class="nav-item">
                                <a id="tab-A" href="#contacts" class="nav-link <cfif contact_expand is 'true'> active</cfif>" data-bs-toggle="tab" role="tab">
                                    All Relationships
                                </a>
                            </li>
                            <li class="nav-item">
                                <a id="tab-B" href="#target" class="nav-link <cfif target_expand is 'true'> active</cfif>" data-bs-toggle="tab" role="tab">
                                    Targeted List
                                </a>
                            </li>
                            <li class="nav-item">
                                <a id="tab-C" href="#followup" class="nav-link <cfif followup_expand is 'true'> active</cfif>" data-bs-toggle="tab" role="tab">
                                    Follow-Up List
                                </a>
                            </li>
                            <li class="nav-item">
                                <a id="tab-D" href="#maintenance" class="nav-link <cfif maintenance_expand is 'true'> active</cfif>" data-bs-toggle="tab" role="tab">
                                    Maintenance List
                                </a>
                            </li>
                        </ul>

                        <!--- Script to handle DataTable column width issues when switching tabs --->
                        <script>
                            $(document).ready(function() {
                                $('a[data-bs-toggle="tab"]').on('shown.bs.tab', function (e) {
                                    var targetPane = $(e.target.getAttribute('href'));
                                    targetPane.find('table.dataTable').each(function() {
                                        var table = $(this).DataTable();
                                        table.columns.adjust();
                                        table.draw();
                                    });
                                });
                            });
                        </script>
                        <!--- Tab Content Panels --->
                        <div id="content" class="tab-content" role="tablist">

                            <!--- All Relationships Tab --->
                            <div id="contacts" class="card tab-pane fade<cfif contact_expand is 'true'> show active</cfif>" role="tabpanel" aria-labelledby="tab-A">
                                <div class="card-header" role="tab" id="heading-A">
                                    <h5 class="mb-0">
                                        <a data-bs-toggle="collapse" href="#collapse-A" aria-expanded="<cfoutput>#contact_expand#</cfoutput>" aria-controls="collapse-A">
                                            All Relationships
                                        </a>
                                    </h5>
                                </div>
                                <div id="collapse-A" class="collapse show" data-bs-parent="#content" role="tabpanel" aria-labelledby="heading-A">
                                    <div class="card-body">
                                        <cfset contacts_table = "contacts_ss" />
                                        <cfinclude template="/include/contacts_table.cfm" />
                                    </div>
                                </div>
                            </div>

                            <!--- Targeted List Tab --->
                            <div id="target" class="card tab-pane fade<cfif target_expand is 'true'> show active</cfif>" role="tabpanel" aria-labelledby="tab-B">
                                <div class="card-header" role="tab" id="heading-B">
                                    <h5 class="mb-0">
                                        <a class="collapsed" data-bs-toggle="collapse" href="#collapse-B" aria-expanded="<cfoutput>#target_expand#</cfoutput>" aria-controls="collapse-B">
                                            Targeted List
                                        </a>
                                    </h5>
                                </div>
                                <div id="collapse-B" class="collapse" data-bs-parent="#content" role="tabpanel" aria-labelledby="heading-B">
                                    <div class="card-body" id="targettest">
                                        <cfset contacts_table = "contacts_ss_target" />
                                        <cfinclude template="/include/contacts_table.cfm" />
                                    </div>
                                </div>
                            </div>

                            <!--- Follow-Up List Tab --->
                            <div id="followup" class="card tab-pane fade<cfif followup_expand is 'true'> show active</cfif>" role="tabpanel" aria-labelledby="tab-C">
                                <div class="card-header" role="tab" id="heading-C">
                                    <h5 class="mb-0">
                                        <a data-bs-toggle="collapse" href="#collapse-C" aria-expanded="<cfoutput>#followup_expand#</cfoutput>" aria-controls="collapse-C">
                                            Follow-Up List
                                        </a>
                                    </h5>
                                </div>
                                <div id="collapse-C" class="collapse" data-bs-parent="#content" role="tabpanel" aria-labelledby="heading-C">
                                    <div class="card-body">
                                        <cfset contacts_table = "contacts_ss_followup" />
                                        <cfinclude template="/include/contacts_table.cfm" />
                                    </div>
                                </div>
                            </div>

                            <!--- Maintenance List Tab --->
                            <div id="maintenance" class="card tab-pane fade<cfif maintenance_expand is 'true'> show active</cfif>" role="tabpanel" aria-labelledby="tab-D">
                                <div class="card-header" role="tab" id="heading-D">
                                    <h5 class="mb-0">
                                        <a data-bs-toggle="collapse" href="#collapse-D" aria-expanded="<cfoutput>#maintenance_expand#</cfoutput>" aria-controls="collapse-D">
                                            Maintenance List
                                        </a>
                                    </h5>
                                </div>
                                <div id="collapse-D" class="collapse" data-bs-parent="#content" role="tabpanel" aria-labelledby="heading-D">
                                    <div class="card-body">
                                        <cfset contacts_table = "contacts_ss_maint" />
                                        <cfinclude template="/include/contacts_table.cfm" />
                                    </div>
                                </div>
                            </div>
                        </div>

                    <cfelse>
                        <!--- GALLERY VIEW: URL-based tab navigation with card gallery --->
                        <cfoutput>
                            <cfset galleryFilterParams = "" />
                            <cfif bytag neq ""><cfset galleryFilterParams = galleryFilterParams & "&bytag=" & urlEncodedFormat(bytag) /></cfif>
                            <cfif byimport neq ""><cfset galleryFilterParams = galleryFilterParams & "&byimport=" & urlEncodedFormat(byimport) /></cfif>

                            <ul class="nav nav-pills navtab-bg nav-justified p-1">
                                <li class="nav-item">
                                    <a href="/app/contacts/?view=glry&ctab=all#galleryFilterParams#" class="nav-link <cfif ctab eq 'all'> active</cfif>">
                                        All Relationships
                                    </a>
                                </li>
                                <li class="nav-item">
                                    <a href="/app/contacts/?view=glry&ctab=target#galleryFilterParams#" class="nav-link <cfif ctab eq 'target'> active</cfif>">
                                        Targeted List
                                    </a>
                                </li>
                                <li class="nav-item">
                                    <a href="/app/contacts/?view=glry&ctab=followup#galleryFilterParams#" class="nav-link <cfif ctab eq 'followup'> active</cfif>">
                                        Follow-Up List
                                    </a>
                                </li>
                                <li class="nav-item">
                                    <a href="/app/contacts/?view=glry&ctab=maint#galleryFilterParams#" class="nav-link <cfif ctab eq 'maint'> active</cfif>">
                                        Maintenance List
                                    </a>
                                </li>
                            </ul>
                        </cfoutput>

                        <!--- Gallery content for the active tab --->
                        <div class="card mt-2">
                            <div class="card-body">
                                <cfswitch expression="#ctab#">
                                    <cfcase value="target">
                                        <cfset contacts_table = "contacts_ss_target" />
                                    </cfcase>
                                    <cfcase value="followup">
                                        <cfset contacts_table = "contacts_ss_followup" />
                                    </cfcase>
                                    <cfcase value="maint">
                                        <cfset contacts_table = "contacts_ss_maint" />
                                    </cfcase>
                                    <cfdefaultcase>
                                        <cfset contacts_table = "contacts_ss" />
                                    </cfdefaultcase>
                                </cfswitch>
                                <cfinclude template="/include/contacts_gallery.cfm" />
                            </div>
                        </div>
                    </cfif>
                </div>
            </div>
        </div>
    </div>
</div><!--- Query for User Tags --->
<cfquery name="tags">
    SELECT tagid, tagname 
    FROM tags_user 
    WHERE userid = <cfqueryparam value="#userid#" cfsqltype="cf_sql_integer">
    ORDER BY tagname
</cfquery>

<!--- Tag Selector Modal --->
<div class="modal fade" id="searchTagModal" tabindex="-1" role="dialog" aria-labelledby="searchTagModalLabel">
    <div class="modal-dialog modal-dialog-slideout modal-sm" role="document">
        <div class="modal-content">
            <div class="modal-header">
                <h5 class="modal-title" id="searchTagModalLabel">Tag Selector</h5>
                <button type="button" class="close" data-bs-dismiss="modal" aria-label="Close">
                    <span>X</span>
                </button>
            </div>
            <div class="modal-body">
                <div class="row">
                    <cfoutput query="tags">
                        <div class="col-md-6">
                            <a href="/app/contacts?bytag=#tagname#">
                                <span class="badge badge-blue">#tagname#</span>
                            </a>
                        </div>
                    </cfoutput>
                </div>
            </div>
            <div class="modal-footer">
                <button type="button" class="btn btn-secondary" data-bs-dismiss="modal">Close</button>
            </div>
        </div>
    </div>
</div>

<!--- Include Import History Query --->
<cfinclude template="/include/qry/imports.cfm" />

<!--- Import History Modal --->
<div class="modal fade" id="importHistoryModal" tabindex="-1" role="dialog" aria-labelledby="importHistoryModalLabel">
    <div class="modal-dialog modal-dialog-slideout modal-sm" role="document">
        <div class="modal-content">
            <div class="modal-header">
                <h5 class="modal-title" id="importHistoryModalLabel">Import History</h5>
                <button type="button" class="close" data-bs-dismiss="modal" aria-label="Close">
                    <span>X</span>
                </button>
            </div>
            <div class="modal-body">
                <cfoutput query="imports">
                    <div class="row">
                        <div class="col-md-12">
                            <a href="/app/contacts/?byimport=#imports.uploadid#">
                                <span class="badge badge-blue">
                                    #dateTimeFormat(imports.timestamp, "d-m-yyyy h:nn tt")# 
                                    (#imports.total_adds# record<cfif imports.recordcount is not "1">s</cfif>)
                                </span>
                            </a>
                            <p style="line-height:6px;">&nbsp;</p>
                        </div>
                    </div>
                </cfoutput>
            </div>
            <div class="modal-footer">
                <button type="button" class="btn btn-secondary" data-bs-dismiss="modal">Close</button>
            </div>
        </div>
    </div>
</div>

<!--- Export Contacts Modal --->
<div id="exportContactsModal" class="modal fade" tabindex="-1" role="dialog" aria-labelledby="exportContactsModalLabel">
    <div class="modal-dialog">
        <div class="modal-content">
            <div class="modal-header">
                <h4 class="modal-title" id="exportContactsModalLabel">Export Contacts</h4>
                <button type="button" class="close" data-bs-dismiss="modal">
                    <i class="mdi mdi-close-thick"></i>
                </button>
            </div>
            <div class="modal-body">
                <form method="post" class="parsley-examples demo-default selectize-close-btn" 
                      data-parsley-excluded="input[type=button], input[type=submit], input[type=reset], input[type=hidden], [disabled], :hidden" 
                      data-parsley-trigger="keyup" data-parsley-validate="" novalidate="" 
                      id="myformexport" name="myformexport" action="/include/exportcontacts.cfm">
                    <div class="form-group col-md-12">
                        <label for="valuetext">Export all selected relationships</label>
                    </div>
                    <div class="form-group text-center col-md-12">
                        <button class="btn btn-primary editable-submit btn-sm waves-effect waves-light" 
                                type="submit" style="background-color: #406e8e; border: #406e8e;">
                            Export
                        </button>
                    </div>
                    <input type="hidden" name="idlist" value="">
                </form>
            </div>
        </div>
    </div>
</div>

<!--- Delete Contacts Modal --->
<div id="batchDeleteModal" class="modal fade" tabindex="-1" role="dialog" aria-labelledby="batchDeleteModalLabel">
    <div class="modal-dialog modal-dialog-centered">
        <div class="modal-content">
            <div class="modal-header">
                <h4 class="modal-title" id="batchDeleteModalLabel">Delete Contacts</h4>
                <button type="button" class="close" data-bs-dismiss="modal">
                    <i class="mdi mdi-close-thick"></i>
                </button>
            </div>
            <div class="modal-body">
                <form method="post" class="parsley-examples demo-default selectize-close-btn"
                      data-parsley-excluded="input[type=button], input[type=submit], input[type=reset], input[type=hidden], [disabled], :hidden"
                      data-parsley-trigger="keyup" data-parsley-validate="" novalidate=""
                      id="myformdelete" name="myformdelete" action="/include/deletecontacts.cfm">
                    <p class="mb-3">Delete all selected relationships?</p>
                    <input type="hidden" name="idlist" value="">

                    <div class="modal-footer">
                        <button type="button" class="btn btn-secondary" data-bs-dismiss="modal">Cancel</button>
                        <button type="submit" class="btn btn-danger">Delete</button>
                    </div>
                </form>
            </div>
        </div>
    </div>
</div>

<!--- System Delete Modal --->
<div id="deleteSystemModal" class="modal fade" tabindex="-1" role="dialog" aria-labelledby="deleteSystemModalLabel">
    <div class="modal-dialog">
        <div class="modal-content">
            <div class="modal-header">
                <h4 class="modal-title" id="deleteSystemModalLabel">System Delete</h4>
                <button type="button" class="close" data-bs-dismiss="modal">
                    <i class="mdi mdi-close-thick"></i>
                </button>
            </div>
            <div class="modal-body">
                <form method="post" class="parsley-examples demo-default selectize-close-btn" 
                      data-parsley-excluded="input[type=button], input[type=submit], input[type=reset], input[type=hidden], [disabled], :hidden" 
                      data-parsley-trigger="keyup" data-parsley-validate="" novalidate="" 
                      id="myformsystemdelete" name="myformsystemdelete" action="/include/deletesystemfromrel.cfm">
                    <div class="form-group col-md-12">
                        <label for="valuetext">Delete system from all selected relationships.</label>
                    </div>
                    <div class="form-group col-md-6">
                        <select id="select-system" name="new_systemid" class="form-control" 
                                data-parsley-required="" data-parsley-error-message="System is required">
                            <option value="">Select a System...</option>
                            <cfoutput query="systemNAMES">
                                <option value="#systemNAMES.id#">#systemNAMES.systemname#</option>
                            </cfoutput>
                        </select>
                    </div>
                    <div class="form-group text-center col-md-12">
                        <button class="btn btn-primary editable-submit btn-sm waves-effect waves-light" 
                                type="submit" style="background-color: #406e8e; border: #406e8e;">
                            Delete System
                        </button>
                    </div>
                    <input type="hidden" name="idlist" value="">
                </form>
            </div>
        </div>
    </div>
</div>

<!--- System Add Modal --->
<div id="addSystemModal" class="modal fade" tabindex="-1" role="dialog" aria-labelledby="addSystemModalLabel">
    <div class="modal-dialog">
        <div class="modal-content">
            <div class="modal-header">
                <h4 class="modal-title" id="addSystemModalLabel">System Selected Update</h4>
                <button type="button" class="close" data-bs-dismiss="modal">
                    <i class="mdi mdi-close-thick"></i>
                </button>
            </div>
            <div class="modal-body">
                <form method="post" class="parsley-examples demo-default selectize-close-btn" 
                      data-parsley-excluded="input[type=button], input[type=submit], input[type=reset], input[type=hidden], [disabled], :hidden" 
                      data-parsley-trigger="keyup" data-parsley-validate="" novalidate="" 
                      id="myformsystem" name="myformsystem" action="/include/tmpcontactgroups.cfm">
                    <div class="form-group col-md-12">
                        <label for="valuetext">Add system to all selected relationships.</label>
                    </div>
                    <div class="form-group col-md-6">
                        <select id="select-system" name="new_systemtype" class="form-control" 
                                data-parsley-required="" data-parsley-error-message="System is required">
                            <option value="">Select a System...</option>
                            <cfloop query="systems">
                                <cfset new_systemname = systems.systemname />
                                <cfset new_select = "" />
                                <cfoutput>
                                    <option value="#new_systemname#" #new_select#>#new_systemname#</option>
                                </cfoutput>
                            </cfloop>
                        </select>
                    </div>
                    <div class="form-group col-md-12">
                        <label for="valuetext">If a relationship already has an active system:</label>
                    </div>
                    <div class="form-group col-md-12">
                        <div class="form-group col-md-5">
                            <div class="form-check mb-2 form-check-success">
                                <input class="form-check-input" type="radio" name="keeplist" value="skip" 
                                       id="customradio2" checked="checked" />
                                <label class="form-check-label" for="customradio2">Skip</label>
                            </div>
                        </div>
                        <div class="form-group col-md-6">
                            <div class="form-check mb-2 form-check-danger">
                                <input class="form-check-input" type="radio" name="keeplist" value="replace" 
                                       id="customradio4" />
                                <label class="form-check-label" for="customradio4">Replace</label>
                            </div>
                        </div>
                    </div>
                    <div class="form-group text-center col-md-12">
                        <button class="btn btn-primary editable-submit btn-sm waves-effect waves-light" 
                                type="submit" style="background-color: #406e8e; border: #406e8e;">
                            Add System
                        </button>
                    </div>
                    <input type="hidden" name="idlist" value="">
                </form>
                <script>
                    $(document).ready(function() {
                        $(".parsley-examples").parsley();
                    });
                </script>
            </div>
        </div>
    </div>
</div>

<!--- Tag Management Modal --->
<div id="updateTagModal" class="modal fade" tabindex="-1" role="dialog" aria-labelledby="updateTagModalLabel">
    <div class="modal-dialog">
        <div class="modal-content">
            <div class="modal-header">
                <h4 class="modal-title" id="updateTagModalLabel">Tag Selected Update</h4>
                <button type="button" class="close" data-bs-dismiss="modal">
                    <i class="mdi mdi-close-thick"></i>
                </button>
            </div>
            <div class="modal-body">
                <form method="post" class="parsley-examples demo-default selectize-close-btn" 
                      data-parsley-excluded="input[type=button], input[type=submit], input[type=reset], input[type=hidden], [disabled], :hidden" 
                      data-parsley-trigger="keyup" data-parsley-validate="" novalidate="" 
                      id="myformtag" name="myformtag" action="/include/tmpcontacttags.cfm">
                    <div class="form-group col-md-12">
                        <label for="valuetext">Select Tag to add or remove from selected relationships</label>
                    </div>
                    <div class="form-group col-md-6">
                        <select id="select-tag" name="new_tagname" class="form-control" 
                                data-parsley-required="" data-parsley-error-message="Tag is required">
                            <option value="">Select a Tag...</option>
                            <cfloop query="tags">
                                <cfset new_tagname = tags.tagname />
                                <cfset new_tagselect = "" />
                                <cfoutput>
                                    <option value="#new_tagname#" #new_tagselect#>#new_tagname#</option>
                                </cfoutput>
                            </cfloop>
                        </select>
                    </div>
                    <div class="form-group col-md-12">
                        <label for="valuetext">Action:</label>
                    </div>
                    <div class="form-group col-md-12">
                        <div class="form-group col-md-5">
                            <div class="form-check mb-2 form-check-success">
                                <input class="form-check-input" type="radio" name="addremove" value="add" 
                                       id="add" checked="checked" />
                                <label class="form-check-label" for="add">Add it</label>
                            </div>
                        </div>
                        <div class="form-group col-md-6">
                            <div class="form-check mb-2 form-check-danger">
                                <input class="form-check-input" type="radio" name="addremove" value="remove" 
                                       id="remove" />
                                <label class="form-check-label" for="remove">Remove it</label>
                            </div>
                        </div>
                    </div>
                    <div class="form-group text-center col-md-12">
                        <button class="btn btn-primary editable-submit btn-sm waves-effect waves-light" 
                                type="submit" style="background-color: #406e8e; border: #406e8e;">
                            Continue
                        </button>
                    </div>
                    <input type="hidden" name="idlist" value="">
                </form>
            </div>
        </div>
    </div>
</div>

<!--- JavaScript for Export Form Handling --->
<script>
    $(document).ready(function() {
        $('#myformexport').on('submit', function(e) {
            // Don't prevent default - allow normal form submission for file download
            // Just close the modal after a short delay
            setTimeout(function() {
                $('#exportContactsModal').modal('hide');
            }, 500);
        });
    });
</script>

<!--- Delete contact confirmation modal (shared by gallery + table views) --->
<div id="contactdelete" class="modal fade" tabindex="-1" aria-labelledby="contactDeleteLabel">
    <div class="modal-dialog">
        <div class="modal-content">
            <div class="modal-header" style="background-color:#c0392b;color:#fff;">
                <h4 class="modal-title" id="contactDeleteLabel">Delete Relationship</h4>
                <button type="button" class="close" data-bs-dismiss="modal">
                    <i class="mdi mdi-close-thick" style="color:#fff;"></i>
                </button>
            </div>
            <div class="modal-body"></div>
        </div>
    </div>
</div>

<script>
    $(document).ready(function () {
        $("#contactdelete").on("show.bs.modal", function (event) {
            var trigger = event.relatedTarget;
            var contactid = $(trigger).data("deleteId");
            $(this).find(".modal-body")
                .html('<div class="text-center p-4"><i class="mdi mdi-loading mdi-spin"></i> Loading...</div>')
                .load("/include/remoteDeleteFormContact.cfm?contactid=" + encodeURIComponent(contactid));
        });
    });
</script>

<!--- Include Footer Scripts --->
<cfset script_name_include = "/include/#ListLast(GetCurrentTemplatePath(), '\')#" />
<cfinclude template="/include/bigbrotherinclude.cfm" />
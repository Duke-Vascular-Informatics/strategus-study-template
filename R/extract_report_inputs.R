# =============================================================================
# R/extract_report_inputs.R  —  PIPELINE STEP 3 (custom step)
#
# PURPOSE
#   Write the result files the sibling <study>-report repo renders from. The
#   report repo never connects to a database, so every query it needs is here.
#   This starter writes the two files every report uses; add the study's own.
#
# INPUTS    the PHYSICAL CDM schema (not the Strategus view overlay)
# OUTPUTS   <outDir>/_report_config.yaml    run settings the report prints
#           <outDir>/agg_cdm_source.csv     Supplementary Table S1 (source data)
#           <outDir>/agg_*.csv              TODO [STUDY]
#
# RULES
#   - Aggregate counts only: no patient-level rows, dates or identifiers.
#   - Suppress small cells HERE, with suppress_small(), before writing. A count
#     from 1 to minCellCount - 1 is written as -minCellCount; the report prints
#     "<5". If a suppressed count can be recovered by subtraction from other
#     published cells, withhold a second cell too (write -1; prints "withheld").
#   - Document each file in the report repo's docs/REPORT_INPUTS.md.
# =============================================================================

#' Small-cell suppression: 1..(min - 1) becomes -min. Zero and NA are unchanged.
suppress_small <- function(x, minCellCount) ifelse(!is.na(x) & x > 0 & x < minCellCount, -minCellCount, x)

#' Reduce cdm_source.cdm_holder to the organization. The field can carry a named
#' contact ("Org - Name name@org"), which must not leave the secure environment.
cdm_holder_org <- function(x) {
  if (length(x) != 1 || is.na(x)) return(NA_character_)
  org <- trimws(sub("\\s+[-\u2013\u2014]\\s+.*$", "", as.character(x)))
  paste(Filter(function(t) !grepl("@", t, fixed = TRUE), strsplit(org, "\\s+")[[1]]), collapse = " ")
}

#' Write the report inputs.
#'
#' @param connectionDetails From DatabaseConnector::createConnectionDetails().
#' @param cdmDatabaseSchema Two-part "database.schema" of the physical CDM.
#' @param databaseName      Name the report prints for this database.
#' @param studyStart,studyEnd Study dates as "YYYY-MM-DD", or NULL if not restricted.
#' @param minCellCount      Smallest count that may be published.
#' @param outDir            Output folder (gitignored).
#' @return outDir, invisibly.
extract_report_inputs <- function(connectionDetails, cdmDatabaseSchema, databaseName,
                                  studyStart = NULL, studyEnd = NULL, minCellCount = 5,
                                  outDir = file.path("output", "report_inputs")) {
  dir.create(outDir, recursive = TRUE, showWarnings = FALSE)
  conn <- DatabaseConnector::connect(connectionDetails)
  on.exit(DatabaseConnector::disconnect(conn), add = TRUE)
  query <- function(sql, ...) {
    d <- DatabaseConnector::querySql(conn, SqlRender::translate(SqlRender::render(sql, ...), "sql server"))
    names(d) <- tolower(names(d))
    d
  }

  # ---- Source data (Supplementary Table S1) ------------------------------------
  # cdm_source_name is left out on purpose: it can identify the server or instance.
  src <- query("SELECT TOP 1 cdm_holder, source_release_date, cdm_release_date, cdm_version, vocabulary_version
                  FROM @cdm.cdm_source;", cdm = cdmDatabaseSchema)
  if (nrow(src)) src$cdm_holder <- cdm_holder_org(src$cdm_holder)
  utils::write.csv(src, file.path(outDir, "agg_cdm_source.csv"), row.names = FALSE, na = "")

  # ---- TODO [STUDY]: the study's own aggregate files ----------------------------

  # ---- Run settings --------------------------------------------------------------
  # No schema names, cohort table names or credentials belong in this file.
  yaml::write_yaml(list(
    project_name           = basename(getwd()),
    cdm_database_name      = databaseName,
    study_start_date       = studyStart,
    study_end_date         = studyEnd,
    extraction_date        = format(Sys.Date()),
    min_cell_count_applied = as.integer(minCellCount)
  ), file.path(outDir, "_report_config.yaml"))
  message("[extract] Report inputs written to ", outDir)
  invisible(outDir)
}

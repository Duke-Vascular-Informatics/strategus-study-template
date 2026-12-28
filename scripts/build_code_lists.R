#!/usr/bin/env Rscript
# =============================================================================
# scripts/build_code_lists.R  —  DEVELOPMENT-TIME, not a pipeline step
#
# PURPOSE
#   List the ICD, CPT, HCPCS, LOINC and RxNorm codes that define each concept set
#   this study runs. The report repo prints them in Supplementary Table S2
#   (computable phenotypes). See docs/PHENOTYPE_DOCUMENTATION.md.
#
#   The source is the concept sets the study EXECUTES, not the phenotype catalog,
#   so the published code list cannot drift from the analysis.
#
# INPUTS
#   inst/Cohorts.csv, inst/cohorts/<id>.json   every concept set in each cohort;
#                                              set_key = "<cohort_id>:<concept set id>"
#   inst/concept_sets.csv (optional)           sets used only by a custom step or by
#                                              hand-authored SQL. Columns: set_key,
#                                              concept_id, concept_name,
#                                              include_descendants, is_excluded, source
#   The shared vocabulary schema (dev SQL Server).
#
# OUTPUTS (vocabulary metadata only, no patient data; commit both)
#   inst/phenotype_source_codes.csv      set_key, set_name, code_system, n_codes,
#                                        codes (every code), codes_short (for print),
#                                        vocabulary_version
#   inst/phenotype_exclusion_codes.csv   same columns: codes the exclusions remove
#
# METHOD
#   1. Resolved set = included concepts (+ descendants when flagged) minus
#      excluded concepts (same rule), as ATLAS resolves a set.
#   2. Codes = (a) source codes that 'Maps to' a member, unless the code also maps
#      to an excluded concept; plus (b) members that are themselves in a listed
#      vocabulary.
#   3. RxNorm at Ingredient level, except DOSE_SETS, which list their named
#      dose-specific concepts (the ingredient alone would mislead).
#   4. codes_short shortens ICD lists with wildcards ("E11.*"). Every wildcard is
#      expanded again and compared with the full list before the file is written;
#      any mismatch stops the script.
#   5. Exclusion codes = codes the included concepts would bring in and the
#      excluded concepts remove, plus excluded RxNorm ingredients.
#
# USAGE (inside the dev container, from the repo root)
#   Rscript scripts/build_code_lists.R
#   Re-run after any change to a concept set and after a vocabulary reload.
# =============================================================================
envOr <- function(name, default) { v <- Sys.getenv(name, unset = ""); if (nzchar(v)) v else default }
Sys.setenv(DATABASECONNECTOR_JAR_FOLDER = envOr("DATABASECONNECTOR_JAR_FOLDER",
                                                "/workspace/synthea-omop-template/drivers/jdbc-runtime"))
VOCAB   <- envOr("OMOP_VOCAB_SCHEMA", "omop_vocab")
SYSTEMS <- c(ICD9CM = "ICD-9-CM", ICD10CM = "ICD-10-CM", ICD9Proc = "ICD-9-CM procedure", ICD10PCS = "ICD-10-PCS",
             CPT4 = "CPT", HCPCS = "HCPCS", LOINC = "LOINC", RxNorm = "RxNorm")

# TODO [STUDY]: cohort ids whose SQL is hand-authored. Their JSON is a placeholder,
#   so its concept sets are NOT what runs: list the real sets in inst/concept_sets.csv.
#   Keep in sync with HAND_AUTHORED in CreateStrategusAnalysisSpecification.R.
HAND_AUTHORED <- integer(0)
# TODO [STUDY]: set_keys defined by dose (for example a high-intensity statin set).
DOSE_SETS <- character(0)
# TODO [STUDY]: set_keys with no billing codes to list (visit or provider concepts).
SKIP      <- character(0)

#' Sort codes with runs of digits compared by value (E11.9 before E11.10).
sort_codes <- function(x) {
  x <- unique(x)
  key <- vapply(regmatches(x, gregexpr("[0-9]+|[^0-9]+", x)), function(p)
    paste(ifelse(grepl("^[0-9]+$", p), sprintf("%012.0f", suppressWarnings(as.numeric(p))), sprintf("%-6s", p)), collapse = ""), "")
  x[order(key)]
}

WILD_SYSTEMS <- c("ICD9CM", "ICD10CM", "ICD9Proc")  # hierarchical codes: a shared stem is a clinical category (CPT and HCPCS numbers are not)
WILD_MIN <- 3L                                       # a wildcard must replace at least this many codes

#' Shorten a list of hierarchical codes with wildcards, without changing what it covers.
#'
#' "STEM*" stands for the stem and every code beneath it. A stem qualifies only when
#' every code the vocabulary holds under it is in the list. Two kinds of code may be
#' absent, because neither can appear on a claim: category headings that cannot be
#' billed, and retired codes that map to no concept (voc$heading marks both). The
#' shortest qualifying stem wins, never shorter than the category (3 characters; 2
#' for ICD-9 procedures). A category with a few codes left out prints as
#' "I69.* (except I69.00, I69.059)" when that is shorter.
#' @param codes Codes in the set. @param voc data.frame(code, heading) of the whole vocabulary.
#' @return Character vector in the sort_codes() order.
shorten_codes <- function(codes, voc, min_stem) {
  gap <- voc$code[!voc$heading & !voc$code %in% codes]   # billable codes the list leaves out
  out <- vapply(codes, function(cd) {
    if (nchar(cd) < min_stem) return(cd)
    for (n in min_stem:nchar(cd)) {
      st <- substr(cd, 1, n)
      if (endsWith(st, ".") || any(startsWith(gap, st))) next
      if (sum(startsWith(codes, st)) < WILD_MIN) return(cd)
      return(paste0(st, if (n == min_stem) ".*" else "*"))
    }
    cd
  }, "", USE.NAMES = FALSE)
  # Whole category with its gaps named, where that is shorter.
  cat_of <- substr(codes, 1, min_stem)
  for (st in unique(cat_of)) {
    here <- cat_of == st; g <- sort_codes(gap[startsWith(gap, st)])
    alt <- sprintf("%s.* (except %s)", st, paste(g, collapse = ", "))
    if (length(g) && nchar(alt) < nchar(paste(unique(out[here]), collapse = ", "))) out[here] <- alt
  }
  unique(out)   # codes are sorted, and a stem's codes print where its first code stood
}

#' Expand a shortened list from its printed text, for the check below.
expand_codes <- function(txt, voc) {
  p <- strsplit(txt, ", (?![^(]*\\))", perl = TRUE)[[1]]   # commas inside "(except ...)" do not separate entries
  unique(unlist(lapply(p, function(q) if (grepl("(except ", q, fixed = TRUE)) {
    x <- strsplit(sub("\\)$", "", q), ".* (except ", fixed = TRUE)[[1]]
    setdiff(voc$code[startsWith(voc$code, x[1])], strsplit(x[2], ", ", fixed = TRUE)[[1]])
  } else if (endsWith(q, "*")) voc$code[startsWith(voc$code, sub("\\.?\\*$", "", q))] else q)))
}

# ==============================================================================
# Concept sets this study runs
# ==============================================================================

#' Concept sets of one circe cohort file, one row per concept.
#' @param id Cohort id. @return data.frame, or NULL when the cohort has no concept set.
read_cohort_sets <- function(id) {
  path <- file.path("inst", "cohorts", paste0(id, ".json"))
  if (!file.exists(path)) stop("*** ", path, " not found, but inst/Cohorts.csv lists cohort ", id, ". ***")
  flag <- function(x) as.integer(isTRUE(x))
  do.call(rbind, lapply(jsonlite::read_json(path)$ConceptSets, function(cs) do.call(rbind, lapply(cs$expression$items, function(it) {
    # includeMapped needs no handling: the source codes it adds are the ones step 2(a) lists anyway,
    # and on an excluded concept the ones step 2(a) already drops.
    data.frame(set_key = paste0(id, ":", cs$id), set_name = cs$name, concept_id = it$concept$CONCEPT_ID,
               include_descendants = flag(it$includeDescendants), is_excluded = flag(it$isExcluded))
  }))))
}

manifest <- utils::read.csv(file.path("inst", "Cohorts.csv"), stringsAsFactors = FALSE)
ids <- setdiff(manifest$cohort_id, c(0, HAND_AUTHORED))   # 0 is the template's example row
if (length(HAND_AUTHORED)) message("[codes] Hand-authored, JSON not read: ", paste(HAND_AUTHORED, collapse = ", "))
sets <- do.call(rbind, lapply(ids, read_cohort_sets))
csv <- file.path("inst", "concept_sets.csv")
if (file.exists(csv)) {
  x <- utils::read.csv(csv, stringsAsFactors = FALSE)
  if (is.null(x$set_name)) x$set_name <- x$set_key
  sets <- rbind(sets, x[, c("set_key", "set_name", "concept_id", "include_descendants", "is_excluded")])
}
if (is.null(sets) || !nrow(sets)) stop("*** No concept sets found. Add cohorts to inst/ (or inst/concept_sets.csv) first. ***")

conn <- DatabaseConnector::connect(DatabaseConnector::createConnectionDetails(
  dbms = "sql server", server = envOr("OMOP_SERVER", envOr("MSSQL_HOST", "mssql_dev")),
  user = envOr("MSSQL_USER", "sa"), password = Sys.getenv("MSSQL_SA_PASSWORD"),
  extraSettings = paste0("database=", envOr("OMOP_DATABASE", "omop_synth"),
                         ";trustServerCertificate=true;portNumber=", envOr("MSSQL_PORT", "1433"))))

#' Run a query once: cohorts often repeat a concept set, and identical SQL returns the stored result.
query_once <- local({
  asked <- character(0); answers <- list()
  function(sql) {
    k <- match(sql, asked)
    if (is.na(k)) {
      d <- DatabaseConnector::querySql(conn, sql); names(d) <- tolower(names(d))
      asked <<- c(asked, sql); answers <<- c(answers, list(d)); k <- length(asked)
    }
    answers[[k]]
  }
})
vv <- DatabaseConnector::querySql(conn, sprintf("SELECT vocabulary_version FROM %s.vocabulary WHERE vocabulary_id = 'None'", VOCAB))[[1]]

# Every code of the hierarchical systems, with whether it can never be on a claim (non-billable heading, or retired and mapped to nothing). Chapter ranges ("E08-E13") are not codes.
voc_all <- DatabaseConnector::querySql(conn, sprintf(
  "SELECT c.vocabulary_id, c.concept_code, c.concept_class_id,
          CASE WHEN c.invalid_reason IS NOT NULL AND NOT EXISTS (SELECT 1 FROM %s.concept_relationship r
            WHERE r.concept_id_1 = c.concept_id AND r.relationship_id = 'Maps to' AND r.invalid_reason IS NULL) THEN 1 ELSE 0 END
     FROM %s.concept c WHERE c.vocabulary_id IN (%s) AND c.concept_code NOT LIKE '%%-%%'",
  VOCAB, VOCAB, paste0("'", WILD_SYSTEMS, "'", collapse = ", ")))
names(voc_all) <- c("sys", "code", "class", "retired")
voc_all$heading <- grepl("nonbill", voc_all$class, ignore.case = TRUE) | voc_all$retired == 1

#' Printed rows for one set: one per code system. @param x Codes (vocabulary_id, concept_code, concept_name).
code_rows <- function(k, x) {
  rows <- list()
  for (v in intersect(names(SYSTEMS), unique(x$vocabulary_id))) {
    r <- unique(x[x$vocabulary_id == v, c("concept_code", "concept_name")])
    # A bare RxNorm number means little to a reader: print the drug name with it.
    codes <- if (v == "RxNorm") sort(sprintf("%s (%s)", r$concept_name, r$concept_code)) else sort_codes(r$concept_code)
    short <- codes
    if (v %in% WILD_SYSTEMS) {
      voc <- voc_all[voc_all$sys == v, ]
      short <- shorten_codes(codes, voc, if (v == "ICD9Proc") 2L else 3L)
      back <- expand_codes(paste(short, collapse = ", "), voc)
      extra <- setdiff(back, codes)
      if (length(setdiff(codes, back)) || !all(extra %in% voc$code[voc$heading])) stop("wildcards change the code list of ", k, " (", v, ")")
    }
    rows[[length(rows) + 1]] <- data.frame(set_key = k, set_name = sets$set_name[match(k, sets$set_key)], code_system = SYSTEMS[[v]], n_codes = length(codes),
                                         codes = paste(codes, collapse = ", "), codes_short = paste(short, collapse = ", "), vocabulary_version = vv)
  }
  rows
}

out <- list(); out_ex <- list()
for (k in setdiff(unique(sets$set_key), SKIP)) {
  it <- sets[sets$set_key == k, ]
  vals <- paste(sprintf("(%d, %d, %d)", as.integer(it$concept_id), as.integer(it$include_descendants), as.integer(it$is_excluded)), collapse = ", ")
  sql <- SqlRender::render("
    WITH items AS (SELECT * FROM (VALUES @vals) v(concept_id, d, x)),
    expanded AS (
      SELECT i.x, ca.descendant_concept_id AS cid FROM items i
        JOIN @v.concept_ancestor ca ON ca.ancestor_concept_id = i.concept_id AND i.d = 1
      UNION SELECT x, concept_id FROM items),
    cs AS (SELECT cid FROM expanded WHERE x = 0 EXCEPT SELECT cid FROM expanded WHERE x = 1),
    ex AS (SELECT cid FROM expanded WHERE x = 1)
    -- (a) source codes that map into the set, unless they also map to an exclusion
    SELECT DISTINCT s.vocabulary_id, s.concept_code, s.concept_class_id, s.concept_name FROM cs
      JOIN @v.concept_relationship cr ON cr.concept_id_2 = cs.cid AND cr.relationship_id = 'Maps to' AND cr.invalid_reason IS NULL
      JOIN @v.concept s ON s.concept_id = cr.concept_id_1
     WHERE s.vocabulary_id IN (@sys)
       AND NOT EXISTS (SELECT 1 FROM @v.concept_relationship cr2 JOIN ex ON ex.cid = cr2.concept_id_2
                        WHERE cr2.concept_id_1 = s.concept_id AND cr2.relationship_id = 'Maps to' AND cr2.invalid_reason IS NULL)
    UNION
    -- (b) members that are themselves in a listed vocabulary
    SELECT c.vocabulary_id, c.concept_code, c.concept_class_id, c.concept_name FROM cs JOIN @v.concept c ON c.concept_id = cs.cid
     WHERE c.vocabulary_id IN (@sys)",
    vals = vals, v = VOCAB, sys = paste0("'", names(SYSTEMS), "'", collapse = ", "))
  x <- query_once(sql)
  if (k %in% DOSE_SETS) {
    # The named dose components only, as "name (RxNorm code)".
    own <- query_once(sprintf("SELECT vocabulary_id, concept_code, concept_class_id, concept_name FROM %s.concept WHERE concept_id IN (%s)",
                                                     VOCAB, paste(it$concept_id[it$is_excluded == 0], collapse = ", ")))
    x <- rbind(x[x$vocabulary_id != "RxNorm", ], own)
  } else x <- x[x$vocabulary_id != "RxNorm" | x$concept_class_id == "Ingredient", ]
  out <- c(out, code_rows(k, x))
  if (any(it$is_excluded == 1)) {
    ing <- query_once(sprintf(
      "SELECT vocabulary_id, concept_code, concept_class_id, concept_name FROM %s.concept
        WHERE concept_id IN (%s) AND vocabulary_id = 'RxNorm' AND concept_class_id = 'Ingredient'",
      VOCAB, paste(it$concept_id[it$is_excluded == 1], collapse = ", ")))
    # The same query without the exclusions, less the codes that stay in the set.
    inc <- it[it$is_excluded == 0, ]
    v0 <- paste(sprintf("(%d, %d, 0)", as.integer(inc$concept_id), as.integer(inc$include_descendants)), collapse = ", ")
    y <- query_once(sub(vals, v0, sql, fixed = TRUE))
    y <- y[y$vocabulary_id != "RxNorm" & !paste(y$vocabulary_id, y$concept_code) %in% paste(x$vocabulary_id, x$concept_code), ]
    out_ex <- c(out_ex, code_rows(k, rbind(y, ing)))
  }
}
DatabaseConnector::disconnect(conn)
res <- do.call(rbind, out)
if (is.null(res)) stop("*** None of the concept sets has a code in a listed vocabulary. ***")
utils::write.csv(res, "inst/phenotype_source_codes.csv", row.names = FALSE)
ex <- do.call(rbind, out_ex)
if (is.null(ex)) ex <- res[0, ]   # no exclusions: write the header only
utils::write.csv(ex, "inst/phenotype_exclusion_codes.csv", row.names = FALSE)
print(res[, c("set_key", "set_name", "code_system", "n_codes")], row.names = FALSE)
none <- setdiff(unique(sets$set_key), c(SKIP, res$set_key)); if (length(none)) cat("No listed codes:", paste(none, collapse = ", "), "\n")

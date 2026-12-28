# Documenting computable phenotypes

Every study report carries the same three supplementary tables. This repo supplies
the facts behind them; the `<study>-report` repo prints them.

| Table | Content | Comes from |
|---|---|---|
| S1 | Source data: holder, release dates, CDM and vocabulary versions, study dates | `R/extract_report_inputs.R` → `agg_cdm_source.csv`, `_report_config.yaml` |
| S2 | Computable phenotypes: use, ATLAS links, published phenotypes and how they compare, codes, clinical definition | `phenotype_library/catalog.yaml` + `scripts/build_code_lists.R` |
| S3 | Cohort and variable definitions: index date, criteria, windows, outcomes, covariates | written in the report repo, from this repo's cohort JSON and `inst/Cohorts.csv` |

The layout and column rules for S2 and S3 are in `omop-report-template`'s
`docs/PHENOTYPE_TABLES.md`.

## A phenotype, a cohort and a variable are different things

- The **clinical definition** (S2, right column) says *what* the condition,
  procedure or drug class is. No codes, windows or table names.
- The **codes** (S2, left column) say *which records* count.
- The **cohort or variable definition** (S3) says *how the study uses them*:
  entry event, first or every event, time window, combination rules, exclusions.

One phenotype can feed several variables, so a window never goes in S2's clinical
definition and a clinical boundary never appears only in S3.

## What to do for each phenotype

1. **Search earlier work first** (Rule 1): the OHDSI Phenotype Library, the lab's
   labeled ATLAS entries, then the workspace catalog.
2. **Record the outcome in the catalog entry**, including when nothing matched:

   | Catalog field | Holds | Printed in S2 |
   |---|---|---|
   | `clinical_definition` | The approved clinical paragraph | Right column |
   | `external_alignment` | ATLAS concept set and cohort ids. `matches_definition: false` hides an entry that differs from the approved definition | Linked ids |
   | `alignment_status` | `matches_dvi`, `diverges_from_dvi: <why>`, `dvi_gap: <what>`, `no_dvi_equivalent` | Tag after the ids |
   | `ohdsi_pl_checked` | Date of the library search. The report build stops without it | — |
   | `ohdsi_pl_links` | Each library entry compared: `pl_id`, `decision`, `decision_reason` | Linked ids and decision |

   `decision` is `aligned`, `aligned_with_deviation` or `deviates`. Most library
   entries are still pending peer review, so do not call one peer reviewed.
3. **Build the code lists** after any concept-set change and after a vocabulary reload:

   ```bash
   Rscript scripts/build_code_lists.R
   ```

   It reads the concept sets inside `inst/cohorts/*.json`, which is what Strategus
   runs. `set_key` is `<cohort_id>:<concept set id>`. Sets used only by a custom
   step, and the real sets behind a hand-authored cohort
   ([CIRCE_ESCAPE_HATCH.md](CIRCE_ESCAPE_HATCH.md)), go in `inst/concept_sets.csv`:

   ```
   set_key,concept_id,concept_name,include_descendants,is_excluded,source
   ```
4. **Commit** `inst/phenotype_source_codes.csv` and
   `inst/phenotype_exclusion_codes.csv`, then rebuild the inventory in the report
   repo (`Rscript extras/build_phenotype_inventory.R`), which copies them.

## Rules

- Never type a code list into the report by hand. The exception is a cohort that
  enters on explicit source codes, where the report's `codes_note` states them.
- When a definition changes, change the cohort JSON, the catalog entry, the ATLAS
  entry and the report's S3 row together.
- These files hold vocabulary metadata only. Never add counts to them.

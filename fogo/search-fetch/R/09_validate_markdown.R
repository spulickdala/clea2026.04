# 09_validate_markdown.R
# Compare the search-scraped results (data/results_all.csv) with the manually-constrained
# second source (data/md_hits.csv from R/08_markdown_hits.R) and write one verdict per LGA.
#
# Usage:  Rscript R/09_validate_markdown.R
# Inputs: data/results_all.csv, data/md_hits.csv, data/md_inventory.csv
# Output: data/md_validation.csv  (one row per LGA; column `md_check` is what the workbook shows)
#         then re-run `Rscript R/03_build_workbook.R all` to add md_check to the Councils sheet.
#
# Term strength (from the `terms` column of md_hits.csv)
#   strong : fogo, food_organics, food_and_garden, food_scraps   -> real FOGO language
#   medium : organics_service, third_bin                         -> ambiguous (a "three-bin" system
#                                                                   can be garden-only)
#   weak   : garden_organics, mandate                            -> garden-only / policy talk
# md_check values (prefix tells you what to do):
#   AGREE ...        docs support the recorded status (and year, where one is recorded)
#   CHECK YEAR ...   FOGO is in the docs but the recorded year is not among the years near FOGO
#   YEAR LEAD ...    status agrees, no year recorded, docs mention candidate years
#   CHECK ...        docs and result may disagree: look at md_validation.csv / md_hits.csv
#   CONTRADICTS? ... docs describe a FOGO start but the result says none / garden only
#   LEAD ...         result is Unknown and the docs mention FOGO
#   NO MD DOCS       no markdown folder for this LGA: this check says nothing
#   NO LEAD          result is Unknown and docs have nothing

suppressPackageStartupMessages({ library(readr); library(dplyr); library(stringr); library(tidyr) })
source("R/config.R")

# ---- settings -----------------------------------------------------------------------------
strong_terms <- c("fogo", "food_organics", "food_and_garden", "food_scraps")
medium_terms <- c("organics_service", "third_bin")
core_terms   <- c("fogo", "food_organics", "food_and_garden")   # "food_scraps" alone is too noisy (compost, chickens)
start_cues   <- "commenc|introduc|roll(ed|ing)?[- ]?out|rollout|launch|started|starts|began|begin"
# snippets with this wording are trials / plans / aspirations, not a live service
not_live_re  <- regex("trial|pilot|investigat|feasib|viab|consider|propos|planned|plan to|plan |strategy|aspir|explor|future|would|could|target|by 20[2-3]\\d|will|mandate|legislat", ignore_case = TRUE)
year_range   <- c(1999, 2035)

rd <- function(p) read_csv(p, show_col_types = FALSE, col_types = cols(.default = "c"))
res  <- rd(path_results_all)
hits <- rd("data/md_hits.csv")
inv  <- rd("data/md_inventory.csv")

docs_lga <- unique(na.omit(inv$lga))

has_term <- function(terms, set) vapply(str_split(terms, ";"), function(x) any(x %in% set), logical(1))
hits <- hits |>
  filter(!is.na(lga)) |>
  mutate(
    is_strong = has_term(terms, strong_terms),
    is_core   = has_term(terms, core_terms),
    is_medium = has_term(terms, medium_terms),
    is_weak   = !is_strong & !is_medium,
    has_cue   = !is.na(date_cues) & str_detect(date_cues, start_cues),
    live_like = is_core & !is.na(date_cues) & str_detect(date_cues, start_cues) & !str_detect(snippet, not_live_re),
    date_flag = date_flag == "TRUE",
    n_terms   = as.integer(n_terms)
  )

years_of <- function(x) {
  y <- suppressWarnings(as.integer(unlist(str_split(na.omit(x), ";"))))
  sort(unique(y[!is.na(y) & y >= year_range[1] & y <= year_range[2]]))
}

# most frequent years near FOGO hits, e.g. "2021(7), 2019(3)" (more useful than the earliest years)
top_years <- function(x, k = 5) {
  y <- suppressWarnings(as.integer(unlist(str_split(na.omit(x), ";"))))
  y <- y[!is.na(y) & y >= year_range[1] & y <= year_range[2]]
  if (!length(y)) return("")
  t <- sort(table(y), decreasing = TRUE)
  t <- utils::head(t, k)
  paste0(names(t), "(", as.integer(t), ")", collapse = ", ")
}

per_lga <- hits |>
  group_by(lga) |>
  summarise(
    n_hits    = n(),
    n_strong  = sum(is_strong), n_medium = sum(is_medium), n_weak = sum(is_weak),
    n_strong_cue = sum(is_strong & has_cue), n_strong_live = sum(live_like),
    years_fogo = paste(years_of(years[is_strong | is_medium]), collapse = ";"),
    years_cue  = paste(years_of(years[(is_strong | is_medium) & has_cue]), collapse = ";"),
    top_fogo   = top_years(years[is_strong | is_medium]),
    top_cue    = top_years(years[(is_strong | is_medium) & has_cue]),
    n_files = n_distinct(paste(folder, file)),
    .groups = "drop"
  )

# the single most useful snippet per LGA: strong, dated, with start cue, most terms
best <- hits |>
  filter(is_strong | is_medium) |>
  mutate(score = live_like * 6 + is_strong * 4 + date_flag * 2 + has_cue * 2 + n_terms / 10) |>
  group_by(lga) |>
  slice_max(score, n = 1, with_ties = FALSE) |>
  ungroup() |>
  transmute(lga, best_file = file, best_heading = heading, best_line = line_no,
            best_years = years, best_snippet = snippet)

first_year <- function(x) suppressWarnings(as.integer(str_extract(x, "\\b(19|20)\\d{2}\\b")))
fmt_years <- function(s, k = 6) {
  y <- unlist(str_split(s, ";")); y <- y[y != ""]
  paste(utils::head(y, k), collapse = ", ")
}

out <- res |>
  select(lga, status, year_started, planned_start, confidence) |>
  left_join(per_lga, by = "lga") |>
  left_join(best, by = "lga") |>
  mutate(across(c(n_hits, n_strong, n_medium, n_weak, n_strong_cue, n_strong_live, n_files), ~ coalesce(.x, 0L)),
         across(c(years_fogo, years_cue, top_fogo, top_cue), ~ coalesce(.x, "")),
         has_docs = lga %in% docs_lga,
         yr_rec  = coalesce(first_year(year_started), if_else(status %in% c("Announced", "Trial"), first_year(planned_start), NA_integer_)))

# vectorised year membership
out$yr_in_fogo <- mapply(function(y, s) !is.na(y) && y %in% years_of(s), out$yr_rec, out$years_fogo)

out <- out |>
  mutate(md_check = case_when(
    status == "N/A - no council" ~ NA_character_,
    !has_docs ~ "NO MD DOCS",
    # --- Rolled out / Announced / Trial: expect FOGO language -----------------------------
    status %in% c("Rolled out", "Announced", "Trial") & n_strong == 0 & n_medium > 0 ~
      "CHECK: only weak FOGO terms in docs (bin/organics-service wording, no 'FOGO' or 'food organics')",
    status %in% c("Rolled out", "Announced", "Trial") & n_strong == 0 ~
      paste0("CHECK: ", status, " but docs have no FOGO terms", if_else(n_hits > 0, " (garden-organics only)", "")),
    status %in% c("Rolled out", "Announced", "Trial") & !is.na(yr_rec) & yr_in_fogo ~
      paste0("AGREE: FOGO in docs and ", yr_rec, " appears near FOGO"),
    status %in% c("Rolled out", "Announced", "Trial") & !is.na(yr_rec) & years_fogo != "" ~
      paste0("CHECK YEAR: recorded ", yr_rec, "; years near FOGO in docs (count): ", top_fogo),
    status %in% c("Rolled out", "Announced", "Trial") & !is.na(yr_rec) ~
      paste0("AGREE: FOGO in docs (no years near hits to check ", yr_rec, ")"),
    status %in% c("Rolled out", "Announced", "Trial") & years_cue != "" ~
      paste0("YEAR LEAD: no year recorded; years near start wording in docs: ", top_cue),
    status %in% c("Rolled out", "Announced", "Trial") & years_fogo != "" ~
      paste0("YEAR LEAD: no year recorded; years near FOGO in docs (count): ", top_fogo),
    status %in% c("Rolled out", "Announced", "Trial") ~ "AGREE: FOGO in docs (no year in docs either)",
    # --- GO only / None found: expect no FOGO language -------------------------------------
    status %in% c("GO only", "None found") & n_strong_live > 0 ~
      paste0("CONTRADICTS?: result is ", status, " but docs describe FOGO starting/running (", n_strong_live, " hits)"),
    status %in% c("GO only", "None found") & n_strong > 0 ~
      paste0("CHECK: result is ", status, " but docs mention FOGO (", n_strong, " hits, trial/planned/aspiration wording)"),
    status %in% c("GO only", "None found") & n_medium > 0 ~
      paste0("AGREE (weak): ", status, "; docs only have bin/organics-service wording"),
    status %in% c("GO only", "None found") ~ paste0("AGREE: ", status, "; no FOGO terms in docs"),
    # --- Unknown ------------------------------------------------------------------------------
    status == "Unknown" & n_strong > 0 ~ paste0("LEAD: result Unknown; docs mention FOGO (", n_strong, " hits)"),
    status == "Unknown" ~ "NO LEAD",
    TRUE ~ NA_character_
  )) |>
  select(lga, status, year_started, planned_start, confidence, md_check, has_docs,
         n_files, n_hits, n_strong, n_medium, n_weak, n_strong_cue, n_strong_live, years_fogo, years_cue, top_fogo, top_cue,
         best_file, best_heading, best_line, best_years, best_snippet) |>
  arrange(lga)

write_csv(out, "data/md_validation.csv")

message("md_check summary (prefix):")
print(out |> filter(!is.na(md_check)) |>
        mutate(verdict = str_extract(md_check, "^[A-Z? ]+")) |>
        count(verdict, sort = TRUE), n = 20)
message("By status x verdict:")
print(out |> filter(!is.na(md_check)) |>
        mutate(verdict = str_extract(md_check, "^[A-Z?]+( YEAR| LEAD)?")) |>
        count(status, verdict) |> pivot_wider(names_from = verdict, values_from = n, values_fill = 0), width = 200)

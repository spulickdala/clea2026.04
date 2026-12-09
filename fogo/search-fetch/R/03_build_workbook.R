# 03_build_workbook.R -- join pilot list + results + events, validate, write xlsx.
# Inputs : data/pilot_councils.csv, data/results.csv, data/events.csv, data/queries.csv
# Output : output/fogo_pilot.xlsx   (sheets: README, Councils, Events, Queries, Checks)
source("R/config.R")
source("R/helpers.R")
source("R/validate.R")
suppressPackageStartupMessages(library(openxlsx))

# Usage: Rscript R/03_build_workbook.R [pilot|all]     (default: pilot)
args  <- commandArgs(trailingOnly = TRUE)
scope <- if (length(args) >= 1) args[1] else "pilot"
stopifnot(scope %in% c("pilot", "all"))

rd <- function(p) read_csv(p, show_col_types = FALSE, col_types = cols(.default = "c"))
if (scope == "pilot") {
  scope_list <- rd(path_pilot)
  results <- rd(path_results); events <- rd(path_events)
  out_path <- path_workbook
  queries <- rd(path_queries)
} else {
  m <- load_master()
  scope_list <- m |> mutate(sa4_overlap_pct = as.character(sa4_overlap_pct))
  results <- rd(path_results_all); events <- rd(path_events_all)
  out_path <- path_workbook_all
  qfiles <- list.files(dir_queries, pattern = "\\.csv$", full.names = TRUE)
  queries <- if (length(qfiles)) bind_rows(lapply(qfiles, rd)) else tibble(lga = character(), state = character(), pass = character(), when = character(), query = character())
}
pilot <- scope_list |> filter(is.na(unincorporated) | unincorporated != "TRUE")
unincorp <- scope_list |> filter(!is.na(unincorporated) & unincorporated == "TRUE")
for (col in setdiff(c(results_cols), names(results))) results[[col]] <- NA_character_

# ---- Councils sheet --------------------------------------------------------
councils <- bind_rows(pilot, unincorp) |>
  select(lga, state, sa4, sa4_overlap_pct) |>
  left_join(results, by = "lga") |>
  mutate(
    status = case_when(str_starts(lga, "Unincorporated") ~ "N/A - no council",
                       TRUE ~ coalesce(status, "Unknown")),
    confidence_reason = if_else(is.na(results$status[match(lga, results$lga)]) & !str_starts(lga, "Unincorporated"),
                                "Not yet processed", confidence_reason),
    # A lookup link to the Internet Archive's nearest snapshot (not a verified snapshot).
    archive_lookup_link = if_else(blank(primary_url), NA_character_,
                                  paste0("https://web.archive.org/web/", primary_url)),
    archive_link = coalesce(archive_link, archive_lookup_link)
  ) |>
  select(
    lga, state, sa4, sa4_overlap_pct,
    status, year_started, year_announced, planned_start, date_precision, coverage,
    bin_lid_colour, accepted_materials, collection_frequency, opt_in_or_paid,
    primary_url, source_type, page_title, source_date, evidence_quote, archive_link,
    secondary_urls, search_query_used, pass_found, evidence_method,
    confidence, confidence_reason, conflict_flag, date_checked, notes
  ) |>
  arrange(state, lga)

# Second-source check against the manually-constrained markdown docs (R/08 + R/09), if available.
if (file.exists("data/md_validation.csv")) {
  mdv <- rd("data/md_validation.csv") |> select(lga, md_check)
  councils <- councils |> left_join(mdv, by = "lga")
} else councils$md_check <- NA_character_

# ---- Manual-attention flags -------------------------------------------------
# attention = High / Medium / Low (blank = nothing flagged); attention_reasons lists why.
# Edit the rules here. High = likely wrong or sources disagree; Medium = weak or unresolved;
# Low = a known gap (Rolled out but no start year).
epa_genuine <- if (file.exists("output/epa_nsw_compare.csv")) {
  rd("output/epa_nsw_compare.csv") |>
    filter((epa_category == "FOGO" & my_category != "FOGO") |
           (epa_category == "GO" & my_category %in% c("None", "?")) |
           (epa_category == "None" & my_category == "?") |
           (epa_category == "Planned" & my_category == "FOGO")) |>
    transmute(lga, epa_note = paste0("EPA NSW list says ", epa_category))
} else tibble(lga = character(), epa_note = character())

planned_yr <- suppressWarnings(as.integer(str_extract(councils$planned_start, "(19|20)\\d{2}")))
flag <- function(cond, text) ifelse(!is.na(cond) & cond, text, NA_character_)
join_reasons <- function(...) {
  m <- cbind(...)
  apply(m, 1, function(r) { r <- r[!is.na(r)]; if (length(r)) paste(r, collapse = "; ") else NA_character_ })
}
high <- join_reasons(
  flag(councils$conflict_flag == "Y" | str_detect(coalesce(councils$notes, ""), fixed("[CONFLICT]")), "sources conflict"),
  flag(str_starts(coalesce(councils$md_check, ""), "CONTRADICTS"), "markdown docs seem to contradict this result"),
  epa_note <- epa_genuine$epa_note[match(councils$lga, epa_genuine$lga)],
  flag(councils$state == "WA" & str_detect(coalesce(councils$sa4, ""), "^Perth|Mandurah") &
         councils$status %in% c("None found", "GO only", "Unknown"), "Perth/Peel metro council without FOGO (state mandate area)"),
  flag(councils$status == "Announced" & !is.na(planned_yr) & planned_yr <= as.integer(format(Sys.Date(), "%Y")),
       "planned start has passed: check if it began"))
medium <- join_reasons(
  flag(str_detect(coalesce(councils$notes, ""), fixed("[STALE]")), "source looks stale"),
  flag(str_starts(coalesce(councils$md_check, ""), "CHECK YEAR"), "year not supported by markdown docs"),
  flag(str_starts(coalesce(councils$md_check, ""), "CHECK:"), "markdown docs disagree or are ambiguous"),
  flag(councils$status == "Unknown", "status Unknown"),
  flag(councils$confidence == "Low" & councils$status %in% c("Rolled out", "Announced", "Trial", "GO only"),
       "Low confidence on a non-None status")
)
low <- join_reasons(
  flag(councils$status == "Rolled out" & blank(councils$year_started),
       ifelse(str_detect(coalesce(councils$md_check, ""), "^YEAR LEAD"), "no start year (markdown has year leads)", "no start year"))
)
councils$attention <- case_when(!is.na(high) ~ "High", !is.na(medium) ~ "Medium", !is.na(low) ~ "Low", TRUE ~ NA_character_)
councils$attention_reasons <- vapply(seq_len(nrow(councils)), function(i) {
  r <- c(high[i], medium[i], low[i]); r <- r[!is.na(r)]
  if (length(r)) paste(r, collapse = "; ") else NA_character_
}, character(1))
councils <- councils |> arrange(factor(attention, levels = c("High", "Medium", "Low")), state, lga)
message("Attention flags: ", paste(names(table(councils$attention)), table(councils$attention), collapse = "; "))

# ---- Validation ------------------------------------------------------------
checks <- validate_all(results, events, pilot$lga)

events <- events |>
  mutate(archive_link = coalesce(archive_link, paste0("https://web.archive.org/web/", source_url))) |>
  arrange(lga, event_date)

# ---- README text -----------------------------------------------------------
readme <- tibble(
  Section = c(
    "What this is", "Scope", "Status values", "Year started", "Confidence",
    "Evidence quotes", "Archive link", "Date precision", "Events sheet", "Checks sheet",
    "Manual attention", "Rebuild"),
  Text = c(
    paste0("FOGO rollout tracker (scope: ", scope, ") for councils in lga_to_sa4.csv. Purpose: research, to build a timeline."),
    "Only councils in lga_to_sa4.csv. Unincorporated areas are listed as N/A - no council and not searched.",
    paste(allowed_status, collapse = " | "),
    "First year any residents received the service. Never inferred from a page's publish date unless the page states the service ran in that period. Blank means not found.",
    "High = council's own page or meeting papers with an explicit statement. Medium = council page with a gap, or news. Low = nothing found or weak absence-of-evidence. See confidence_reason on each row.",
    "Quotes were extracted from fetched pages by an automated reader and may be lightly paraphrased. Open the primary URL to confirm before relying on any quote.",
    "A lookup link to the Internet Archive's nearest snapshot for the primary URL. It is a link pattern, not a confirmed saved snapshot.",
    "Applies to the year/planned dates on the row: Day, Month, Year or Unknown.",
    "One row per milestone (announced, trial, rolled out, expanded, paused), each with its own source.",
    "Rule checks from R/validate.R. Fix every ERROR; review WARN; INFO is a to-do list (unprocessed, Unknown and Low-confidence rows).",
    "Councils sheet columns attention + attention_reasons, with row colour: red = High (sources conflict, markdown or EPA list contradicts, metro WA without FOGO, planned date passed); amber = Medium (stale source, Unknown, Low confidence on a non-None status, year or text not supported by markdown docs); blue = Low (Rolled out, no start year). Sorted High first. Rules are in R/03_build_workbook.R.",
    "Edit the CSVs in data/, then run: Rscript R/03_build_workbook.R pilot|all"
  )
)

# ---- Write workbook --------------------------------------------------------
wb <- createWorkbook()
hdr <- createStyle(textDecoration = "bold", fgFill = "#1F3A5F", fontColour = "#FFFFFF",
                   wrapText = TRUE, valign = "top", border = "bottom")
wrap <- createStyle(wrapText = TRUE, valign = "top")
statusStyles <- list(
  "Rolled out" = createStyle(fgFill = "#D9EAD3"), "Announced" = createStyle(fgFill = "#FFF2CC"),
  "Trial" = createStyle(fgFill = "#FCE5CD"),      "GO only" = createStyle(fgFill = "#EAD1DC"),
  "None found" = createStyle(fgFill = "#EEEEEE"), "Unknown" = createStyle(fgFill = "#F4CCCC"),
  "N/A - no council" = createStyle(fgFill = "#EEEEEE"))

put <- function(name, df, widths = NULL, link_cols = character(), freeze_col = 1) {
  addWorksheet(wb, name)
  writeData(wb, name, df, headerStyle = hdr)
  addStyle(wb, name, wrap, rows = 2:(nrow(df) + 1), cols = seq_len(ncol(df)), gridExpand = TRUE, stack = TRUE)
  freezePane(wb, name, firstRow = TRUE, firstActiveCol = freeze_col + 1)
  addFilter(wb, name, rows = 1, cols = seq_len(ncol(df)))
  if (is.null(widths)) widths <- pmin(pmax(nchar(names(df)) + 2, 12), 40)
  setColWidths(wb, name, cols = seq_len(ncol(df)), widths = widths)
  for (cn in intersect(link_cols, names(df))) {
    j <- match(cn, names(df))
    for (i in which(!blank(df[[cn]]) & str_starts(df[[cn]], "http"))) {
      writeFormula(wb, name, startCol = j, startRow = i + 1,
        x = makeHyperlinkString(df[[cn]][i], text = df[[cn]][i]))
    }
  }
}

put("README", readme, widths = c(18, 120))
put("Councils", councils,
    widths = c(24, 7, 26, 9, 12, 8, 9, 10, 10, 13, 12, 28, 18, 22, 45, 14, 30, 16, 55, 45, 45, 45, 9, 14, 11, 40, 10, 11, 60, 70, 10, 70),
    link_cols = c("primary_url", "archive_link"), freeze_col = 1)
put("Events", events,
    widths = c(22, 13, 12, 10, 28, 45, 14, 14, 55, 45, 11, 40),
    link_cols = c("source_url", "archive_link"), freeze_col = 1)
put("Queries", queries |> select(lga, state, pass, when, query),
    widths = c(24, 7, 7, 28, 100), freeze_col = 1)
put("Checks", checks, widths = c(8, 24, 45, 90), freeze_col = 0)

# row highlighting for manual attention (every column except status, which keeps its own colour)
att_styles <- list(High = createStyle(fgFill = "#F8B4B4"), Medium = createStyle(fgFill = "#FCE5A8"), Low = createStyle(fgFill = "#E8F1FA"))
sc0 <- match("status", names(councils))
other_cols <- setdiff(seq_len(ncol(councils)), sc0)
for (a in names(att_styles)) {
  rows <- which(councils$attention == a) + 1
  if (length(rows)) addStyle(wb, "Councils", att_styles[[a]], rows = rows, cols = other_cols, gridExpand = TRUE, stack = TRUE)
}
# status colouring + dropdowns on Councils
sc <- match("status", names(councils))
for (s in names(statusStyles)) {
  rows <- which(councils$status == s) + 1
  if (length(rows)) addStyle(wb, "Councils", statusStyles[[s]], rows = rows, cols = sc, stack = TRUE)
}
n <- nrow(councils) + 1
dv <- function(col, vals, sheet = "Councils", nrows = 700) {
  j <- match(col, names(if (sheet == "Councils") councils else events))
  dataValidation(wb, sheet, cols = j, rows = 2:nrows, type = "list", value = paste0('"', paste(vals, collapse = ","), '"'))
}
suppressWarnings({
  dv("status", allowed_status); dv("confidence", allowed_conf); dv("coverage", allowed_cover)
  dv("date_precision", allowed_prec); dv("source_type", allowed_srctype)
  dv("event_type", allowed_event, "Events"); dv("date_precision", allowed_prec, "Events")
})

dir.create("output", showWarnings = FALSE)
saveWorkbook(wb, out_path, overwrite = TRUE)
fix_dangling_rels(out_path)

message("Wrote ", out_path)
message("Status counts:"); print(count(councils, status))
message("Checks: ", paste(names(table(checks$level)), table(checks$level), collapse = "; "))
print(filter(checks, level != "INFO"), n = Inf, width = 140)

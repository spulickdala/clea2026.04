# 13_markdown_extract.R
# Pull rollout-date candidates and "previous state" wording out of the markdown second source.
# Works ONLY on the pre-filtered snippets in data/md_hits.csv (built by R/08), so it never reads whole documents.
# Does NOT change your workbook: it writes a review file you can compare against it.
#
# Usage (project root):  Rscript R/13_markdown_extract.R [data/master_clean.csv]
# Output: data/md_extract.csv   one row per FOGO-ish council (Rolled out / Announced / Trial)
#   date_candidates   FY labels found near live start wording, with counts, e.g. "FY21-22 x3 (month) | FY20-21 x1"
#   date_verdict      MATCH / DIFFERS / NO MASTER DATE / NO CANDIDATE   (vs your year_started or planned_start)
#   prev_signal       GO + 2-bin / 2-bin / BOTH (conflict) / none, from wording near FOGO terms
#   *_snippet         the best supporting snippet (file + line so you can open it)
#   need_context      TRUE if a wider read of specific lines is worth doing (see R/14 idea: sed -n 'a,bp' file)

suppressPackageStartupMessages({ library(readr); library(dplyr); library(stringr); library(tidyr) })
args <- commandArgs(trailingOnly = TRUE)
master_path <- if (length(args) >= 1) args[1] else "data/master_clean.csv"

rd <- function(p) read_csv(p, show_col_types = FALSE, col_types = cols(.default = "c"))
master <- rd(master_path)
hits   <- rd("data/md_hits.csv") |> filter(!is.na(lga))
fogo_status <- c("Rolled out", "Announced", "Trial")
target <- master |> filter(status %in% fogo_status) |> select(lga, state, status, year_started, planned_start, previous_state)

core_terms <- c("fogo", "food_organics", "food_and_garden")
has_term <- function(terms, set) vapply(str_split(terms, ";"), function(x) any(x %in% set), logical(1))
hits <- hits |> mutate(is_core = has_term(terms, core_terms),
                       is_org = has_term(terms, c(core_terms, "organics_service", "third_bin", "garden_organics")),
                       cue = !is.na(date_cues) & str_detect(date_cues, "commenc|introduc|roll(ed|ing)?[- ]?out|rollout|launch|started|starts|began|begin|go live|went live"))

# plans / aspirations are not a start date
not_live_re <- regex("trial|pilot|investigat|feasib|viab|consider|propos|plan to|strateg|aspir|explor|would|could|target|by 20[2-3]\\d|mandate|legislat|budget", ignore_case = TRUE)

# ---- date candidates -------------------------------------------------------------------------------------
months <- c(jan = 1, feb = 2, mar = 3, apr = 4, may = 5, jun = 6, jul = 7, aug = 8, sep = 9, oct = 10, nov = 11, dec = 12)
fy_lab <- function(s) sprintf("FY%02d-%02d", s %% 100, (s + 1) %% 100)
mon_re  <- regex("\\b(?:\\d{1,2}(?:st|nd|rd|th)?\\s+)?(jan(?:uary)?|feb(?:ruary)?|mar(?:ch)?|apr(?:il)?|may|june?|july?|aug(?:ust)?|sep(?:t(?:ember)?)?|oct(?:ober)?|nov(?:ember)?|dec(?:ember)?)\\.?,?\\s+((?:19|20)\\d{2})\\b", ignore_case = TRUE)
fyr_re  <- regex("\\b((?:19|20)\\d{2})\\s*[-/]\\s*(\\d{2})\\b")
year_re <- regex("\\b((?:19|20)\\d{2})\\b")

extract_dates <- function(s) {
  out <- character()
  m <- str_match_all(s, mon_re)[[1]]
  if (nrow(m)) for (i in seq_len(nrow(m))) {
    mo <- months[[str_sub(tolower(m[i, 2]), 1, 3)]]; y <- as.integer(m[i, 3])
    out <- c(out, paste0(fy_lab(if (mo >= 7) y else y - 1), " (month)"))
  }
  s2 <- str_replace_all(s, mon_re, " ")
  f <- str_match_all(s2, fyr_re)[[1]]
  if (nrow(f)) for (i in seq_len(nrow(f))) if (as.integer(f[i, 3]) == (as.integer(f[i, 2]) + 1) %% 100) out <- c(out, paste0(fy_lab(as.integer(f[i, 2])), " (FY stated)"))
  s3 <- str_replace_all(s2, fyr_re, " ")
  y <- str_match_all(s3, year_re)[[1]][, 2]
  y <- as.integer(y[as.integer(y) >= 1999 & as.integer(y) <= 2035])
  if (length(y)) out <- c(out, paste0(fy_lab(y), " (year only)"))
  out
}

live <- hits |> filter(is_core, cue, !str_detect(snippet, not_live_re))
cand <- live |>
  mutate(dates = lapply(snippet, extract_dates)) |>
  select(lga, file, line_no, snippet, dates) |> unnest(dates) |>
  separate(dates, c("fy", "kind"), sep = " \\(", extra = "merge") |> mutate(kind = str_remove(kind, "\\)$"))
rank_kind <- c("month" = 1, "FY stated" = 2, "year only" = 3)
cand_sum <- cand |>
  group_by(lga, fy) |>
  summarise(n = n(), best_kind = names(rank_kind)[min(rank_kind[kind])], ex_file = first(file), ex_line = first(line_no), ex_snip = first(snippet), .groups = "drop") |>
  arrange(lga, best_kind != "month", desc(n))
cand_txt <- cand_sum |> group_by(lga) |>
  summarise(date_candidates = paste0(fy, " x", n, " (", best_kind, ")", collapse = " | "),
            top_fy = first(fy), top_kind = first(best_kind), top_n = first(n),
            date_snippet = paste0("[", first(ex_file), ":", first(ex_line), "] ", str_trunc(first(ex_snip), 280)), .groups = "drop")

# ---- previous state --------------------------------------------------------------------------------------
go_re <- regex(paste0(
  "(existing|current|already[^.]{0,30}|previous(ly)?[^.]{0,30})\\s*(green|garden)\\s*(waste|organics)?\\s*(bin|service|collection)|",
  "(upgrad|convert|expand)\\w*[^.]{0,40}(green|garden)[^.]{0,30}(bin|service)|",
  "add(ing|ed)?\\s+food\\s+(scraps|waste|organics)|food\\s+(scraps|waste|organics)\\s+(can|will)\\s+(now\\s+)?(be\\s+)?(added|accepted|included)|",
  "(GO|garden organics)\\s+(to|into)\\s+FOGO|FOGO\\s+upgrade"), ignore_case = TRUE)
two_re <- regex(paste0(
  "(introduc|new|additional|extra)\\w*\\s+(third|3rd)\\s+bin|third\\s+bin\\s+(will|to)\\s+(be\\s+)?(introduc|rolled|deliver)|",
  "(currently|only)\\s+(have|has|receive|provide)\\w*[^.]{0,40}(two|2)[- ]?bin|no\\s+(green|garden|organics)\\s+(waste\\s+)?(bin|service|collection)|",
  "(not|never)\\s+(had|received|offered)[^.]{0,30}(green|garden|organics)"), ignore_case = TRUE)
prev <- hits |> filter(is_org) |>
  mutate(go = str_detect(snippet, go_re), two = str_detect(snippet, two_re)) |>
  filter(go | two)
prev_sum <- prev |> group_by(lga) |>
  summarise(n_go = sum(go & !two), n_two = sum(two & !go), n_both = sum(go & two),
            prev_file = first(file[order(!(go & !two) & !(two & !go))]), prev_line = first(line_no[order(!(go & !two) & !(two & !go))]),
            prev_snippet = str_trunc(first(snippet[order(!(go & !two) & !(two & !go))]), 280), .groups = "drop") |>
  mutate(prev_signal = case_when((n_go > 0 & n_two > 0) | n_both > 0 ~ "BOTH (conflict)", n_go > 0 ~ "GO + 2-bin", n_two > 0 ~ "2-bin", TRUE ~ "none"),
         prev_snippet = paste0("[", prev_file, ":", prev_line, "] ", prev_snippet))

# ---- assemble --------------------------------------------------------------------------------------------
first_fy <- function(x) str_extract(x, "FY\\d{2}-\\d{2}")
out <- target |>
  left_join(cand_txt, by = "lga") |> left_join(prev_sum |> select(lga, prev_signal, prev_snippet), by = "lga") |>
  mutate(master_fy = coalesce(first_fy(year_started), first_fy(planned_start)),
         date_verdict = case_when(is.na(top_fy) ~ "NO CANDIDATE",
                                  is.na(master_fy) ~ "NO MASTER DATE",
                                  str_detect(date_candidates, fixed(master_fy)) ~ "MATCH",
                                  TRUE ~ "DIFFERS"),
         prev_signal = coalesce(prev_signal, "none"),
         prev_vs_master = case_when(prev_signal %in% c("none", "BOTH (conflict)") ~ NA_character_,
                                    previous_state == "Unknown" ~ "NEW",
                                    previous_state == prev_signal ~ "AGREE", TRUE ~ "DIFFERS"),
         need_context = date_verdict %in% c("DIFFERS", "NO CANDIDATE") & status == "Rolled out" | prev_signal == "BOTH (conflict)") |>
  select(lga, state, status, year_started, planned_start, date_verdict, date_candidates, date_snippet,
         previous_state, prev_signal, prev_vs_master, prev_snippet, need_context) |>
  arrange(date_verdict, lga)
write_csv(out, "data/md_extract.csv")

message("Date verdicts:"); print(count(out, status, date_verdict))
message("Previous-state signals vs current previous_state:"); print(count(out, previous_state, prev_signal))
print(count(out, prev_vs_master))

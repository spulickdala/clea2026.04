# 06_spotcheck_sample.R -- stratified sample of rows for manual checking (~10%).
# Samples at least 1 row per state, oversamples Low / Medium confidence, and always
# includes rows with a conflict flag or ERROR. Output: output/spotcheck_sample.csv
source("R/config.R")
res <- read_csv(path_results_all, show_col_types = FALSE, col_types = cols(.default = "c"))
m <- load_master() |> select(lga, state)
chk <- read_csv("data/merge_report.csv", show_col_types = FALSE, col_types = cols(.default = "c"))
res <- res |> left_join(m, by = "lga")

set.seed(pilot_seed)
rate <- c(High = 0.05, Medium = 0.15, Low = 0.30)
pick <- res |>
  mutate(p = coalesce(unname(rate[confidence]), 0.30)) |>
  group_by(state) |>
  mutate(draw = runif(n()) < p | row_number() == which.min(runif(n()))) |>   # at least one per state
  ungroup() |>
  mutate(forced = conflict_flag %in% "Y" | lga %in% chk$lga[chk$level == "ERROR"],
         sampled = draw | forced) |>
  filter(sampled) |>
  transmute(lga, state, status, year_started, confidence, primary_url, evidence_quote,
            reason = case_when(forced ~ "conflict/error", TRUE ~ paste(confidence, "sample")),
            checker_ok = "", checker_notes = "")
dir.create("output", showWarnings = FALSE)
write_csv(pick, "output/spotcheck_sample.csv")
message("Spot-check rows: ", nrow(pick), " of ", nrow(res), " (", round(100 * nrow(pick) / nrow(res)), "%)")

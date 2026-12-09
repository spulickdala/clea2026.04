# 05_merge_batches.R -- merge worker output into one results table, validate, update progress.
# Inputs : data/results.csv + data/events.csv (pilot), data/batches/done/*_results.csv / *_events.csv
# Outputs: data/results_all.csv, data/events_all.csv, data/progress.csv, data/merge_report.csv
# Rules  : every batch file must have exactly the columns in config.R (results_cols / events_cols).
#          If a council appears more than once, the row with the latest date_checked wins.
source("R/config.R")
source("R/validate.R")

rd <- function(p) read_csv(p, show_col_types = FALSE, col_types = cols(.default = "c"))
conform <- function(df, cols, label) {
  extra <- setdiff(names(df), cols)
  if (length(extra)) stop(label, ": unexpected columns: ", paste(extra, collapse = ", "))
  for (cn in setdiff(cols, names(df))) df[[cn]] <- NA_character_
  df[cols]
}

res_files <- list.files(dir_done, pattern = "_results\\.csv$", full.names = TRUE)
ev_files  <- list.files(dir_done, pattern = "_events\\.csv$",  full.names = TRUE)

parts <- list(conform(rd(path_results), results_cols, path_results) |> mutate(source_file = "pilot"))
for (f in res_files) parts[[length(parts) + 1]] <- conform(rd(f), results_cols, f) |> mutate(source_file = basename(f))
results <- bind_rows(parts)

dupes <- results |> count(lga) |> filter(n > 1)
if (nrow(dupes)) message("Duplicate councils across files (latest date_checked wins): ", paste(dupes$lga, collapse = "; "))
results <- results |> arrange(lga, desc(date_checked)) |> distinct(lga, .keep_all = TRUE)

eparts <- list(conform(rd(path_events), events_cols, path_events))
for (f in ev_files) eparts[[length(eparts) + 1]] <- conform(rd(f), events_cols, f)
events <- bind_rows(eparts) |> distinct()
events <- events |> filter(lga %in% results$lga)

m <- load_master() |> filter(!unincorporated)
checks <- validate_all(results |> select(-source_file), events, m$lga)

write_csv(results |> select(-source_file), path_results_all)
write_csv(events, path_events_all)
write_csv(checks, "data/merge_report.csv")

# progress: done if a results row exists; needs_review if it has an ERROR or Low/Unknown
err_l <- unique(checks$lga[checks$level == "ERROR"])
prog <- m |> transmute(lga, state) |>
  left_join(results |> transmute(lga, status, confidence, source_file), by = "lga") |>
  mutate(stage = case_when(is.na(status) ~ "todo",
                           lga %in% err_l ~ "error",
                           status == "Unknown" | confidence == "Low" ~ "needs_review",
                           TRUE ~ "done"),
         updated = format(Sys.time(), "%Y-%m-%d %H:%M"))
old_b <- if (file.exists(path_progress)) rd(path_progress) |> select(lga, batch_id) else tibble(lga = character(), batch_id = character())
prog <- prog |> left_join(old_b, by = "lga") |> select(lga, state, batch_id, stage, status, confidence, source_file, updated)
write_csv(prog, path_progress)

message("Merged ", nrow(results), " council rows and ", nrow(events), " events.")
print(count(prog, stage))
print(count(checks, level))
message("Details: data/merge_report.csv")

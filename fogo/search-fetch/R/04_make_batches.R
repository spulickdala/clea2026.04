# 04_make_batches.R -- split all councils into batches (one state per batch) and
# create the progress tracker. Safe to re-run: existing progress is kept.
# Output: data/batches/todo/batch_###_<STATE>.csv, data/batches/queries/..., data/progress.csv
source("R/config.R")

m <- load_master() |> filter(!unincorporated)
stopifnot(!any(m$state == "UNRESOLVED"))

# councils already finished in the pilot are not re-queued
pilot_done <- if (file.exists(path_results)) read_csv(path_results, show_col_types = FALSE, col_types = cols(.default = "c"))$lga else character()
todo <- m |> filter(!(lga %in% pilot_done)) |> arrange(state, lga)

batches <- todo |>
  group_by(state) |>
  mutate(chunk = ceiling(row_number() / batch_size)) |>
  ungroup() |>
  arrange(state, chunk) |>
  group_by(state, chunk) |> mutate(key = paste(state, chunk, sep = "_")) |> ungroup()
batches <- batches |> mutate(batch_id = sprintf("batch_%03d_%s", match(key, unique(key)), state))

dir.create(dir_todo, showWarnings = FALSE, recursive = TRUE)
dir.create(dir_queries, showWarnings = FALSE, recursive = TRUE)
dir.create(dir_done, showWarnings = FALSE, recursive = TRUE)
for (b in unique(batches$batch_id)) {
  d <- batches |> filter(batch_id == b) |> select(lga, state, sa4, sa4_overlap_pct, batch_id)
  write_csv(d, file.path(dir_todo, paste0(b, ".csv")))
  system2("Rscript", c("R/02_make_queries.R", file.path(dir_todo, paste0(b, ".csv")),
                       file.path(dir_queries, paste0(b, "_queries.csv"))), stdout = FALSE, stderr = FALSE)
}

prog_new <- batches |> transmute(lga, state, batch_id, stage = "todo", updated = NA_character_)
if (file.exists(path_progress)) {
  old <- read_csv(path_progress, show_col_types = FALSE, col_types = cols(.default = "c"))
  prog_new <- prog_new |> anti_join(old, by = "lga") |> bind_rows(old, .)
}
write_csv(prog_new, path_progress)

message("Batches: ", n_distinct(batches$batch_id), "  Councils queued: ", nrow(batches), " (excluding ", length(pilot_done), " already done in the pilot)")
print(batches |> count(state, name = "councils") |> left_join(batches |> distinct(state, batch_id) |> count(state, name = "batches"), by = "state"))

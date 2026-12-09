# 04b_split_batches.R -- split large todo batches into halves so each worker gets more
# tool budget per council (workers have a ceiling of roughly 90-100 tool calls).
# Usage: Rscript R/04b_split_batches.R batch_012_Qld batch_013_Qld ...
# Creates <id>a / <id>b todo + query files and removes the original todo/queries files.
source("R/config.R")
ids <- commandArgs(trailingOnly = TRUE)
prog <- read_csv(path_progress, show_col_types = FALSE, col_types = cols(.default = "c"))
for (id in ids) {
  f <- file.path(dir_todo, paste0(id, ".csv"))
  if (!file.exists(f)) { message("skip (no todo file): ", id); next }
  d <- read_csv(f, show_col_types = FALSE)
  if (nrow(d) <= 12) { message("skip (small): ", id); next }
  half <- ceiling(nrow(d) / 2)
  parts <- list(a = d[seq_len(half), ], b = d[(half + 1):nrow(d), ])
  base <- sub("^(batch_\\d+)_(.*)$", "\\1", id); st <- sub("^(batch_\\d+)_(.*)$", "\\2", id)
  for (k in names(parts)) {
    nid <- paste0(base, k, "_", st)
    p <- parts[[k]] |> mutate(batch_id = nid)
    write_csv(p, file.path(dir_todo, paste0(nid, ".csv")))
    system2("Rscript", c("R/02_make_queries.R", file.path(dir_todo, paste0(nid, ".csv")),
                         file.path(dir_queries, paste0(nid, "_queries.csv"))), stdout = FALSE, stderr = FALSE)
    prog$batch_id[prog$lga %in% p$lga] <- nid
  }
  file.remove(f, file.path(dir_queries, paste0(id, "_queries.csv")))
  message(id, " -> ", paste0(base, c("a", "b"), "_", st, collapse = ", "))
}
write_csv(prog, path_progress)

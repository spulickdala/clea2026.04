# 07_check_batch.R -- validate ONE batch's output without touching any shared file.
# Usage: Rscript R/07_check_batch.R <batch_id>      e.g. Rscript R/07_check_batch.R batch_021_Vic  (batch id is the ONLY argument)
# Exits with status 1 if any ERROR (so workers can loop until clean).
source("R/config.R")
source("R/validate.R")
args <- commandArgs(trailingOnly = TRUE)
stopifnot(length(args) == 1)
b <- args[1]
rd <- function(p) read_csv(p, show_col_types = FALSE, col_types = cols(.default = "c"))

todo <- rd(file.path(dir_todo, paste0(b, ".csv")))
rf <- file.path(dir_done, paste0(b, "_results.csv"))
ef <- file.path(dir_done, paste0(b, "_events.csv"))
if (!file.exists(rf)) stop("Missing ", rf)
if (!file.exists(ef)) stop("Missing ", ef)
res <- rd(rf); ev <- rd(ef)

bad_cols <- setdiff(names(res), results_cols); miss_cols <- setdiff(results_cols, names(res))
if (length(bad_cols))  stop("Unexpected results columns: ", paste(bad_cols, collapse = ", "))
if (length(miss_cols)) stop("Missing results columns: ", paste(miss_cols, collapse = ", "))
bad_e <- setdiff(names(ev), events_cols); miss_e <- setdiff(events_cols, names(ev))
if (length(bad_e) || length(miss_e)) stop("Events columns wrong. Unexpected: ", paste(bad_e, collapse = ","), " Missing: ", paste(miss_e, collapse = ","))
if (!identical(names(res), results_cols)) message("Note: results columns are not in the standard order (merge will reorder).")

missing <- setdiff(todo$lga, res$lga)
chk <- validate_all(res, ev, todo$lga) |> filter(!(rule == "Not yet processed" & !(lga %in% missing)))
message("Councils in batch: ", nrow(todo), "; rows written: ", nrow(res), "; missing: ", length(missing))
if (length(missing)) message("MISSING: ", paste(missing, collapse = "; "))
print(count(res, status))
print(filter(chk, level %in% c("ERROR", "WARN")), n = Inf, width = 160)
if (any(chk$level == "ERROR") || length(missing)) quit(status = 1)
message("OK: no errors.")

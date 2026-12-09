# 10_safari_review.R
# Manual review helper: each time you press Enter, open web searches for the next N councils
# in Safari (one tab per council). macOS only (uses `open -a Safari`).
#
# The councils come from the Councils sheet of output/fogo_all.xlsx, in the order the sheet is
# sorted (High attention first, then Medium, then Low). The console shows, for each council,
# the recorded status/year and WHY it was flagged, so you know what to look for.
#
# Usage (from the project root)
#   Rscript R/10_safari_review.R                      # High + Medium councils, 5 per Enter
#   Rscript R/10_safari_review.R --tier=High          # only High
#   Rscript R/10_safari_review.R --tier=High,Medium,Low
#   Rscript R/10_safari_review.R --n=3                # 3 councils per Enter
#   Rscript R/10_safari_review.R --with-url           # also open each row's recorded source URL
#   Rscript R/10_safari_review.R --restart            # ignore saved progress, start from the top
#   Rscript R/10_safari_review.R --dry-run            # print the URLs instead of opening Safari
#   Rscript R/10_safari_review.R --xlsx=output/fogo_all.xlsx
#
# At the prompt:  Enter = next batch   r = reopen the last batch   q = quit
# Progress is saved in data/safari_review_progress.txt, so next time it carries on where you stopped.

suppressPackageStartupMessages({ library(openxlsx) })

# ---- settings (edit these) ------------------------------------------------------------------
# {lga} is replaced by the council name (state suffix like "(NSW)" is turned into the state name).
query_template <- '"{lga}" council FOGO food organics garden organics bin start date'
progress_file  <- "data/safari_review_progress.txt"

# ---- args -----------------------------------------------------------------------------------
args <- commandArgs(trailingOnly = TRUE)
get_arg <- function(name, default) {
  hit <- grep(paste0("^--", name, "="), args, value = TRUE)
  if (length(hit)) sub(paste0("^--", name, "="), "", hit[1]) else default
}
n_per     <- as.integer(get_arg("n", "5"))
tiers     <- strsplit(get_arg("tier", "High,Medium"), ",")[[1]]
xlsx_path <- get_arg("xlsx", "output/fogo_all.xlsx")
with_url  <- "--with-url" %in% args
dry_run   <- "--dry-run" %in% args
restart   <- "--restart" %in% args

# ---- load the list ---------------------------------------------------------------------------
d <- read.xlsx(xlsx_path, sheet = "Councils")
d <- d[!is.na(d$attention) & d$attention %in% tiers, , drop = FALSE]
if (!nrow(d)) stop("No councils with attention in: ", paste(tiers, collapse = ", "))
total <- nrow(d)

start <- 1L
if (!restart && file.exists(progress_file)) {
  start <- suppressWarnings(as.integer(readLines(progress_file, n = 1)))
  if (is.na(start) || start < 1 || start > total + 1) start <- 1L
}

# ---- helpers ---------------------------------------------------------------------------------
state_names <- c(NSW = "NSW", Vic = "Victoria", Qld = "Queensland", WA = "Western Australia",
                 SA = "South Australia", Tas = "Tasmania", NT = "Northern Territory", ACT = "ACT")
make_url <- function(lga, state) {
  name <- sub("\\s*\\((NSW|Vic|Qld|WA|SA|Tas|NT|ACT)\\)$", "", lga)
  q <- gsub("{lga}", name, query_template, fixed = TRUE)
  if (grepl("\\((NSW|Vic|Qld|WA|SA|Tas|NT|ACT)\\)$", lga) && !is.na(state)) q <- paste(q, state_names[[state]])
  paste0("https://www.google.com/search?q=", utils::URLencode(q, reserved = TRUE))
}
open_safari <- function(urls) {
  if (dry_run) { cat(paste0("   [dry-run] ", urls, collapse = "\n"), "\n"); return(invisible()) }
  system2("open", c("-a", "Safari", shQuote(urls)))
}
show_batch <- function(idx) {
  urls <- character()
  for (i in idx) {
    r <- d[i, ]
    yr <- if (!is.na(r$year_started)) paste0(", started ", r$year_started)
          else if (!is.na(r$planned_start)) paste0(", planned ", r$planned_start) else ""
    cat(sprintf("\n[%d/%d] %s (%s)  %s | %s%s | confidence %s\n", i, total, r$lga, r$state,
                r$attention, r$status, yr, r$confidence))
    cat("   why: ", r$attention_reasons, "\n", sep = "")
    if (!is.na(r$md_check)) cat("   markdown check: ", r$md_check, "\n", sep = "")
    urls <- c(urls, make_url(r$lga, r$state))
    if (with_url && !is.na(r$primary_url)) urls <- c(urls, r$primary_url)
  }
  open_safari(urls)
}

# ---- loop ------------------------------------------------------------------------------------
cat(sprintf("%d councils to review (%s). Starting at %d. Enter = next %d, r = reopen last, q = quit.\n",
            total, paste(tiers, collapse = "+"), start, n_per))
con <- file("stdin"); open(con)
pos <- start; last <- NULL
repeat {
  if (pos > total) { cat("\nAll done.\n"); break }
  cat(sprintf("\n-- Enter to open councils %d-%d of %d (r = repeat last, q = quit) > ",
              pos, min(pos + n_per - 1, total), total))
  ans <- tolower(trimws(readLines(con, n = 1)))
  if (!length(ans)) break                      # stdin closed
  if (ans == "q") break
  if (ans == "r" && !is.null(last)) { show_batch(last); next }
  idx <- pos:min(pos + n_per - 1, total)
  show_batch(idx)
  last <- idx
  pos <- max(idx) + 1
  writeLines(as.character(pos), progress_file)
}
close(con)
cat("\nProgress saved. Next time you will resume at council", pos, "of", total, "\n")

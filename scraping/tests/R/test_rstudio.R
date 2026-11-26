# Exercise RStudio-style source() without requiring an IDE or council HTTP.
root <- normalizePath(file.path(dirname(sub("^--file=", "", grep("^--file=", commandArgs(), value = TRUE)[1])), "../.."))
script <- file.path(root, "crawl_council_reports.R")
workspace <- tempfile("rstudio-source-", tmpdir = Sys.getenv("TMPDIR", tempdir()))
dir.create(workspace)
old_wd <- getwd()
setwd(workspace)
runner <- new.env(parent = globalenv())
source(script, local = runner, chdir = FALSE)
stopifnot(identical(getwd(), normalizePath(workspace)), identical(runner$root, root))
stopifnot(exists("run_council_reports", envir = runner, inherits = FALSE))
stopifnot(exists("crawl_registry", envir = runner, inherits = FALSE))
stopifnot(!exists("crawl_registry", envir = globalenv(), inherits = FALSE))
stopifnot(length(list.files(workspace, all.files = TRUE, no.. = TRUE)) == 0L)
cat("PASS source from unrelated working directory without auto-run or global leakage\n")

# Console calls use named R arguments and return the useful result invisibly.
coverage_path <- file.path(workspace, "coverage output")
result <- withVisible(runner$run_council_reports("coverage", output_dir = coverage_path,
                                              start_year = 2010, end_year = 2010))
seeds <- read.csv(file.path(root, "data/lgas/council_seeds.csv"))
stopifnot(is.data.frame(result$value), !result$visible,
          nrow(result$value) == nrow(seeds) * 2L,
          all(result$value$status == "not_crawled"),
          file.exists(file.path(coverage_path, "coverage.csv")))
cat("PASS named Console arguments and returned coverage data\n")

# Interactive errors are ordinary catchable errors, never quit() calls.
failure <- tryCatch(runner$run_council_reports("crawl", output_dir = file.path(workspace, "no-crawl")),
                    error = identity)
stopifnot(inherits(failure, "error"), !file.exists(file.path(workspace, "no-crawl")))
stopifnot(inherits(tryCatch(runner$run_council_reports("not-a-command"), error = identity), "error"))
cat("PASS errors preserve the R session and crawl safety gates\n")

# Check argument translation without issuing a network request.
original_main <- runner$main
runner$main <- identity
args <- runner$run_council_reports("crawl", council = "nsw-example", max_pages = 2,
                                 retry_failed = TRUE, refresh = FALSE, all = FALSE, limit = NULL)
stopifnot(identical(args, c("crawl", "--council", "nsw-example", "--max-pages", "2", "--retry-failed")))
stopifnot(inherits(tryCatch(runner$run_council_reports("crawl", "unnamed"), error = identity), "error"))
runner$main <- original_main
cat("PASS underscore options, switches and omitted NULL values\n")

# Source repeatedly and through a relative path without consuming Rscript's
# --file argument for this test harness as the crawler's script path.
setwd(root)
second <- new.env(parent = globalenv())
source("crawl_council_reports.R", local = second)
stopifnot(identical(second$root, root), is.function(second$run_council_reports))
setwd(old_wd)
cat("PASS repeated relative source and retained CLI/source separation\n")

root <- normalizePath(file.path(dirname(sub("^--file=", "", grep("^--file=", commandArgs(), value=TRUE)[1])), "../.."))
.libPaths(c(file.path(root, ".r-library"), .libPaths()))
source(file.path(root, "src/R/crawler.R"))
now <- as.POSIXct("2026-11-25 00:00:00", tz="GMT")
stopifnot(retry_after_seconds("120", now) == 120)
stopifnot(retry_after_seconds("Wed, 25 Nov 2026 00:02:00 GMT", now) == 120)
stopifnot(retry_after_seconds("0", now) == 0)
cat("PASS full Retry-After seconds and HTTP date\n")
cfg <- jsonlite::fromJSON(file.path(root, "crawler_config.json")); cfg$user_agent <- "Synthetic/1 (test@example.invalid)"
cfg$delay_seconds <- -1
path <- file.path(tempdir(), "invalid-config.json"); jsonlite::write_json(cfg, path, auto_unbox = TRUE, null = "null")
stopifnot(inherits(tryCatch(read_config(path), error = function(e) e), "error"))
cat("PASS invalid configuration rejected before HTTP\n")
cfg$delay_seconds <- 0; cfg$max_pages_per_council <- 2
jsonlite::write_json(cfg, path, auto_unbox = TRUE, null = "null")
stopifnot(read_config(path)$max_pages_per_council == 2)

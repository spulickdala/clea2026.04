# RStudio: open this file and click Source, then call run_council_reports().
# Sourcing only loads the functions; it never starts a crawl or exits R.
.council_cli <- sys.nframe() == 0L && !interactive()
script <- local({
  # source() carries its own filename. Prefer it to --file, which can belong
  # to an outer test script or another program that is sourcing this file.
  source_paths <- unlist(lapply(sys.frames(), function(frame) {
    path <- get0("ofile", envir = frame, inherits = FALSE)
    if (is.character(path) && length(path) == 1L && !is.na(path)) path else NULL
  }), use.names = FALSE)
  cli_paths <- if (.council_cli) sub("^--file=", "", grep("^--file=", commandArgs(), value = TRUE)) else character()
  candidates <- c(rev(source_paths), cli_paths)
  # Also support running the whole editor buffer from a project directory.
  directory <- getwd()
  repeat {
    candidates <- c(candidates, file.path(directory, "crawl_council_reports.R"),
                    file.path(directory, "scraping", "crawl_council_reports.R"),
                    file.path(directory, "fogo", "scraping", "crawl_council_reports.R"))
    parent <- dirname(directory)
    if (identical(parent, directory)) break
    directory <- parent
  }
  for (path in candidates) {
    if (file.exists(path) && basename(path) == "crawl_council_reports.R" &&
        file.exists(file.path(dirname(path), "src/R/crawler.R"))) {
      return(normalizePath(path, mustWork = TRUE))
    }
  }
  stop("Cannot locate the crawler project. Source crawl_council_reports.R using its full path, or set the working directory to the scraping project.")
})
root <- dirname(script)
.libPaths(c(file.path(root, ".r-library"), .libPaths()))
source(file.path(root, "src/R/crawler.R"), local = TRUE)
usage <- function() cat("Usage: Rscript crawl_council_reports.R COMMAND [options]\n",
  "Commands:\n",
  "  seeds --input-dir PATH --output PATH [--supplement PATH] (offline)\n",
  "  validate-seeds --seeds PATH --output PATH --limit N [--config PATH] [--user-agent STRING] (network)\n",
  "  crawl --seeds PATH --config PATH --output-dir PATH (--council ID | --limit N | --all) [--max-pages N] [--start-year N] [--end-year N] [--retry-failed] [--refresh]\n",
  "  coverage --seeds PATH --output-dir PATH [--start-year N] [--end-year N] (offline)\n",
  "RStudio: Source this file, then use run_council_reports(command, named_options...).\n",
  "Use underscores in R option names, e.g. output_dir, start_year, max_pages.\n", sep = "")
resolve_path <- function(x) if (grepl("^(/|~)", x)) path.expand(x) else file.path(root, x)
parse_args <- function(args, allowed, switches = character()) {
  out <- list(); i <- 1L
  while (i <= length(args)) {
    flag <- args[i]
    if (!startsWith(flag, "--") || !substring(flag, 3) %in% c(allowed, switches)) stop("Unknown option: ", flag)
    key <- substring(flag, 3)
    if (key %in% switches) out[[key]] <- TRUE
    else { i <- i + 1L; if (i > length(args) || startsWith(args[i], "--")) stop("Missing value for --", key); out[[key]] <- args[i] }
    i <- i + 1L
  }
  out
}
required <- function(opts, names) { for (key in names) if (is.null(opts[[key]])) stop("Missing --", key) }
number <- function(x, default = NULL) { if (is.null(x)) return(default); n <- suppressWarnings(as.integer(x)); if (is.na(n) || n < 1 || as.character(n) != x) stop("Expected positive integer: ", x); n }
validate_seeds <- function(path, output, limit, config_path, user_agent = NULL) {
  seeds <- read_registry(path)
  cfg <- read_config(config_path, user_agent)
  dbdir <- tempfile("r-validation-", tmpdir = Sys.getenv("TMPDIR")); dir.create(dbdir)
  on.exit(unlink(dbdir, recursive = TRUE), add = TRUE)
  db <- open_state(dbdir); on.exit(DBI::dbDisconnect(db), add = TRUE)
  for (i in seq_len(min(nrow(seeds), limit))) {
    url <- seeds$canonical_url[i]
    if (!nzchar(url) || grepl("lga.sa.gov.au/sa-councils/councils-listing|dlgWV.qld.gov.au", url, ignore.case = TRUE)) {
      seeds$validation_status[i] <- "needs_resolution"
      seeds$notes[i] <- trimws(paste(seeds$notes[i],"Council website unresolved; no request made"))
      next
    }
    r <- tryCatch(polite_request(db, url, cfg, new.env(parent = emptyenv()), url, character(),
      council=seeds$council_id[i],seed_validation=TRUE), error = function(e) e)
    if (inherits(r, "error") || r$status != 200) { seeds$validation_status[i] <- "failed"; seeds$notes[i] <- paste(seeds$notes[i], if (inherits(r, "error")) conditionMessage(r) else paste("HTTP", r$status)) }
    else {
      final <- canonical_seed_url(r$url)
      if (!nzchar(final)) { seeds$validation_status[i] <- "failed"; seeds$notes[i] <- paste(seeds$notes[i],"Invalid final seed destination") }
      else {
        seeds$validation_status[i] <- "validated"; seeds$canonical_url[i] <- final
        chain <- DBI::dbGetQuery(db,"SELECT from_url,to_url FROM redirects WHERE council_id=?",params=list(seeds$council_id[i]))
        if (nrow(chain)) seeds$notes[i] <- trimws(paste(seeds$notes[i],"Validation redirects:",paste(paste(chain$from_url,chain$to_url,sep=" -> "),collapse="; ")))
      }
    }
  }
  write_csv(seeds, output)
  write_csv(DBI::dbGetQuery(db,"SELECT council_id,from_url,to_url,http_status FROM redirects"),
    paste0(tools::file_path_sans_ext(output),"_redirects.csv"))
  checked <- seeds$validation_status[seq_len(min(nrow(seeds),limit))]
  cat("Checked seed rows:",length(checked),"; validated:",sum(checked=="validated"),
      "; failed:",sum(checked=="failed"),"; unresolved:",sum(checked=="needs_resolution"),"\n")
  invisible(seeds)
}
main <- function(args) {
  if (!length(args) || args[1] %in% c("--help", "-h", "help")) { usage(); return(invisible(NULL)) }
  command <- args[1]; args <- args[-1]
  if (length(args) == 1 && args[1] == "--help") { usage(); return(invisible(NULL)) }
  if (command == "seeds") {
    o <- parse_args(args, c("input-dir", "output", "supplement")); required(o, c("input-dir", "output"))
    x <- extract_seeds(resolve_path(o[["input-dir"]]), resolve_path(o$output), if (!is.null(o$supplement)) resolve_path(o$supplement))
    cat("Extracted", nrow(x), "seed rows\n")
    invisible(x)
  } else if (command == "validate-seeds") {
    o <- parse_args(args, c("seeds", "output", "limit", "config", "user-agent")); required(o, c("seeds", "output", "limit"))
    validate_seeds(resolve_path(o$seeds), resolve_path(o$output), number(o$limit), resolve_path(o$config %||% "crawler_config.json"), o[["user-agent"]])
  } else if (command == "crawl") {
    o <- parse_args(args, c("seeds", "config", "output-dir", "council", "limit", "max-pages", "start-year", "end-year"), c("all", "retry-failed", "refresh"))
    required(o, c("output-dir"))
    crawl_registry(resolve_path(o$seeds %||% "data/lgas/council_seeds.csv"), resolve_path(o$config %||% "crawler_config.json"), resolve_path(o[["output-dir"]]),
      councils = o$council, limit = number(o$limit), all = isTRUE(o$all), max_pages = number(o[["max-pages"]]),
      start_year = number(o[["start-year"]]), end_year = number(o[["end-year"]]),
      retry_failed = isTRUE(o[["retry-failed"]]), refresh = isTRUE(o$refresh))
    cat("Crawl state and exports:", resolve_path(o[["output-dir"]]), "\n")
    invisible(resolve_path(o[["output-dir"]]))
  } else if (command == "coverage") {
    o <- parse_args(args, c("seeds", "output-dir", "start-year", "end-year")); required(o, c("output-dir"))
    x <- coverage_matrix(resolve_path(o$seeds %||% "data/lgas/council_seeds.csv"), resolve_path(o[["output-dir"]]),
      number(o[["start-year"]], 2010L), number(o[["end-year"]], as.integer(format(Sys.Date(), "%Y"))))
    cat("Coverage rows:", nrow(x), "\n")
    invisible(x)
  } else stop("Unknown command: ", command)
}

# R-friendly entry point. Keep all existing validation and crawl safety gates
# in main() rather than maintaining a second implementation for the IDE.
run_council_reports <- function(command, ...) {
  command <- match.arg(command, c("seeds", "validate-seeds", "crawl", "coverage"))
  options <- list(...)
  names <- names(options)
  if (length(options) && (is.null(names) || any(!nzchar(names)) || anyDuplicated(names)))
    stop("Supply uniquely named options, e.g. output_dir = 'data/crawl-r'.")
  args <- command
  for (i in seq_along(options)) {
    value <- options[[i]]
    if (is.null(value)) next
    name <- gsub("_", "-", names[i], fixed = TRUE)
    if (length(value) != 1L || is.na(value) || !is.atomic(value))
      stop("Option ", names[i], " must be a single non-missing value.")
    if (name %in% c("all", "retry-failed", "refresh")) {
      if (!is.logical(value)) stop("Option ", names[i], " must be TRUE or FALSE.")
      if (isTRUE(value)) args <- c(args, paste0("--", name))
    } else {
      args <- c(args, paste0("--", name), as.character(value))
    }
  }
  invisible(main(args))
}

if (.council_cli) {
  tryCatch(main(commandArgs(trailingOnly = TRUE)), error = function(e) { message("Error: ", conditionMessage(e)); quit(status = 1) })
} else if (interactive()) {
  message("Council crawler loaded. Call run_council_reports() with an explicit command and named options; usage() lists the commands. No crawl has started.")
}

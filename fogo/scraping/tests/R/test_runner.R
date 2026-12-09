root <- normalizePath(file.path(dirname(sub("^--file=", "", grep("^--file=", commandArgs(), value=TRUE)[1])), "../.."))
path <- file.path(root, "runner.R")
expressions <- parse(path)
stopifnot(any(vapply(expressions, function(x) is.call(x) && identical(x[[1]], as.name("<-")) && identical(x[[2]], as.name("run_council_pilot")), logical(1))))
options(council.runner.autorun = FALSE)
e <- new.env(parent=globalenv()); source(path, local=e)
d <- tempfile("runner-test-", tmpdir=Sys.getenv("TMPDIR")); dir.create(d)
registry <- e$read_registry(file.path(root,"data/lgas/council_seeds.csv"))
seed <- registry[1,,drop=FALSE]; input <- file.path(d,"input.csv"); e$write_csv(seed,input)
raw_seed <- seed$seed_url
calls <- 0L; batches <- 0L
# Stub the transport seam: runner control flow must not certify failed seeds.
e$run_council_reports <- function(command, ...) {
  args <- list(...)
  if(command == "validate-seeds") {
    calls <<- calls+1L
    s <- e$read_registry(args$seeds)
    stopifnot(s$seed_url == raw_seed, s$canonical_url == "https://www.alburycity.nsw.gov.au/")
    s$validation_status <- "failed"; s$notes <- "synthetic HTTP 403"
    e$write_csv(s,args$output); return(s)
  }
  stop("Crawl must not start after failed validation")
}
err <- tryCatch(e$run_council_pilot(seeds_path=input, output_dir=file.path(d,"failed")),error=identity)
stopifnot(inherits(err,"error"),grepl("synthetic HTTP 403",conditionMessage(err)), calls==1L)
cat("PASS failed validation stops with real reason; original seed URL preserved\n")
e$run_council_reports <- function(command, ...) {
  args <- list(...)
  if(command == "validate-seeds") {
    s <- e$read_registry(args$seeds); s$validation_status <- "validated"; e$write_csv(s,args$output); return(s)
  }
  batches <<- batches+1L
  stopifnot(args$council==seed$council_id, args$max_pages==2L, isTRUE(args$retry_failed))
  db <- e$open_state(args$output_dir)
  DBI::dbExecute(db,"INSERT OR REPLACE INTO frontier(council_id,url,status) VALUES(?,?,'queued')",params=list(seed$council_id,"https://www.alburycity.nsw.gov.au/pending"))
  DBI::dbDisconnect(db)
  manifest <- e$empty_table(e$manifest_columns)
  e$write_csv(manifest,file.path(args$output_dir,"report_manifest.csv"))
}
err <- tryCatch(e$run_council_pilot(seeds_path=input, output_dir=file.path(d,"bounded"),max_batches=2L,max_pages=2L),error=identity)
stopifnot(inherits(err,"error"),grepl("No valid PDF",conditionMessage(err)),batches==2L)
stopifnot(file.exists(file.path(d,"bounded","runner_summary.json")))
cat("PASS bounded batches; zero PDFs cannot be reported as success\n")
# Invalid budgets must fail before any requests.
err <- tryCatch(e$run_council_pilot(max_batches=0),error=identity)
stopifnot(inherits(err,"error"))
cat("PASS invalid budget rejected before network\n")

e$run_council_reports <- function(command, ...) {
  args <- list(...)
  if(command == "validate-seeds") {
    cfg <- e$read_config(args$config)
    stopifnot(cfg$require_validated_seeds)
    if (isTRUE(cfg$allow_external_report_downloads)) stopifnot(!"eservice.alburycity.nsw.gov.au" %in% unlist(cfg$allowed_external_hosts))
    else stopifnot("eservice.alburycity.nsw.gov.au" %in% unlist(cfg$allowed_external_hosts))
    s <- e$read_registry(args$seeds); s$validation_status <- "validated"; e$write_csv(s,args$output); return(s)
  }
  db <- e$open_state(args$output_dir)
  DBI::dbExecute(db,"INSERT INTO frontier(council_id,url,status) VALUES(?,?,'done')",params=list(seed$council_id,"https://www.alburycity.nsw.gov.au/report"))
  DBI::dbDisconnect(db)
  dir.create(file.path(args$output_dir,"reports"))
  pdf <- file.path(args$output_dir,"reports","test.pdf")
  grDevices::pdf(pdf); graphics::plot.new(); graphics::text(.5,.5,"SYNTHETIC TEST Annual Report 2010-11"); grDevices::dev.off()
  m <- as.data.frame(as.list(setNames(rep("",length(e$manifest_columns)),e$manifest_columns)))
  m$council_id <- seed$council_id; m$local_path <- "reports/test.pdf"
  m$sha256 <- digest::digest(file=pdf,algo="sha256"); m$report_type <- "annual_report"
  m$verification_status <- "needs_review"; m$period_end_year <- "2011"
  e$write_csv(m,file.path(args$output_dir,"report_manifest.csv"))
}
result <- e$run_council_pilot(seeds_path=input,output_dir=file.path(d,"success"))
stopifnot(result$valid_pdf_files==1L, result$batches==1L, result$verified_rows==0L)
cat("PASS valid PDF bytes/hash checked; no invented verified coverage; approved host scoped to pilot\n")

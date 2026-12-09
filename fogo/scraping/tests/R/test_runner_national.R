root <- normalizePath(file.path(dirname(sub("^--file=","",grep("^--file=",commandArgs(),value=TRUE)[1])),"../.."))
options(council.runner.autorun=FALSE)
e <- new.env(parent=globalenv()); source(file.path(root,"runner.R"),local=e)
stopifnot(exists("run_all_councils",envir=e,inherits=FALSE))
d <- tempfile("national-runner-",tmpdir=Sys.getenv("TMPDIR")); dir.create(d)
seeds <- e$read_registry(file.path(root,"data/lgas/council_seeds.csv"))[1:3,,drop=FALSE]
seeds$source_file <- "SYNTHETIC runner fixture"
input <- file.path(d,"seeds.csv"); e$write_csv(seeds,input)
checks <- 0L; batches <- 0L
# This seam verifies orchestration, not fabricated live results. Real transport
# and redirect behavior are exercised in test_seed_redirects.R/local fixtures.
e$run_council_reports <- function(command,...) {
  args <- list(...)
  if(command=="validate-seeds") {
    checks <<- checks+1L
    stopifnot(args$limit==3L)
    s <- e$read_registry(args$seeds)
    s$validation_status <- c("validated","failed","validated")
    s$notes[2] <- "SYNTHETIC HTTP 403"
    e$write_csv(s,args$output); return(s)
  }
  stopifnot(command=="crawl",isTRUE(args$all),is.null(args$council),args$max_pages==2L,args$start_year==2010L,isTRUE(args$retry_failed))
  selected <- e$read_registry(args$seeds)
  stopifnot(identical(selected$council_id,seeds$council_id[c(1,3)]),all(selected$validation_status=="validated"))
  batches <<- batches+1L
  db <- e$open_state(args$output_dir)
  for (i in seq_len(nrow(selected))) DBI::dbExecute(db,"INSERT OR REPLACE INTO frontier(council_id,url,status) VALUES(?,?,?)",params=list(selected$council_id[i],selected$canonical_url[i],if(batches==1L) "queued" else "done"))
  DBI::dbDisconnect(db)
  e$write_csv(e$empty_table(e$manifest_columns),file.path(args$output_dir,"report_manifest.csv"))
}
result <- e$run_all_councils(seeds_path=input,registry_dir=file.path(d,"registry"),output_dir=file.path(d,"output"),max_batches=2L,max_pages=2L)
stopifnot(checks==1L,batches==2L,result$ready_councils==2L,result$needs_attention==1L,result$manifest_rows==0L)
stopifnot(file.exists(file.path(d,"registry/council_seeds_ready.csv")),file.exists(file.path(d,"registry/council_seeds_needing_attention.csv")),file.exists(file.path(d,"output/runner_summary.json")))
cat("PASS full-registry validation, ready/attention separation and bounded all-council batches\n")
batches <- 1L
result <- e$run_all_councils(seeds_path=input,registry_dir=file.path(d,"registry"),output_dir=file.path(d,"output"),revalidate=FALSE,max_batches=1L,max_pages=2L)
stopifnot(checks==1L,result$ready_councils==2L)
cat("PASS resume can reuse checked registry without revalidation\n")
stopifnot(inherits(tryCatch(e$run_all_councils(max_batches=0),error=identity),"error"))
cat("PASS invalid national budget fails before network\n")
# The default Source action must use the national runner, not the pilot.
expr <- parse(file.path(root,"runner.R"))
text <- paste(vapply(expr,function(x) paste(deparse(x),collapse=" "),character(1)),collapse="\n")
stopifnot(grepl("national_result <- run_all_councils()",text,fixed=TRUE))
cat("PASS Source defaults to national workflow; pilot remains explicit\n")

root <- normalizePath(file.path(dirname(sub("^--file=", "",grep("^--file=",commandArgs(),value=TRUE)[1])),"../.."))
.libPaths(c(file.path(root,".r-library"),.libPaths()))
e <- new.env(parent=globalenv()); source(file.path(root,"crawl_council_reports.R"),local=e)
run_seed_fixture <- function() {
  d <- tempfile("seed-redirect-",tmpdir=Sys.getenv("TMPDIR")); dir.create(d)
  system2("python3",c(shQuote(file.path(root,"tests/R/external_fixture_server.py")),shQuote(d)),wait=FALSE,stdout=file.path(d,"server.log"),stderr=file.path(d,"server.log"))
  for(i in 1:100) {if(file.exists(file.path(d,"port.txt"))) break; Sys.sleep(.05)}
  stopifnot(file.exists(file.path(d,"port.txt")))
  on.exit(tools::pskill(as.integer(readLines(file.path(d,"pid.txt"))),tools::SIGTERM),add=TRUE)
  port <- readLines(file.path(d,"port.txt")); base <- paste0("http://council.test:",port)
  original <- e$public_request_addresses
  e$public_request_addresses <- function(url, ...) {
    if (httr2::url_parse(url)$hostname %in% c("council.test","cdn.test","second.test")) {
      original(url,resolver=function(host) "93.184.216.34"); return("127.0.0.1")
    }
    original(url,...)
  }
  cfg <- jsonlite::fromJSON(file.path(root,"crawler_config.json"))
  cfg$user_agent <- "SyntheticSeedFixture/1.0"; cfg$respect_robots <- FALSE; cfg$delay_seconds <- 0; cfg$max_retries <- 0
  cfg$allow_external_report_downloads <- FALSE; cfg$allow_seed_redirects <- TRUE
  config <- file.path(d,"config.json"); jsonlite::write_json(cfg,config,auto_unbox=TRUE,null="null")
  seed <- e$seed_row("Shire of Example","NSW",paste0(base,"/seed-redirect"),"SYNTHETIC TEST")
  path <- file.path(d,"seed.csv"); out <- file.path(d,"validated.csv"); e$write_csv(seed,path)
  printed <- capture.output(checked <- e$validate_seeds(path,out,1L,config))
  stopifnot(any(grepl("Checked seed rows:",printed,fixed=TRUE)))
  stopifnot(checked$validation_status=="validated",checked$seed_url==seed$seed_url,
            checked$canonical_url==paste0("http://second.test:",port,"/seed-home"))
  audit <- read.csv(file.path(d,"validated_redirects.csv"),colClasses="character")
  stopifnot(nrow(audit)==2L,all(audit$council_id==seed$council_id),grepl("redirect",checked$notes,ignore.case=TRUE))
  cat("PASS public cross-host seed redirects, final canonical URL, original source and audit\n")
  bad <- seed; bad$canonical_url <- paste0(base,"/private-report.pdf"); bad$validation_status <- "validated"
  e$write_csv(bad,path); checked <- e$validate_seeds(path,out,1L,config)
  stopifnot(checked$validation_status=="failed",grepl("Private|non-public",checked$notes),checked$canonical_url==bad$canonical_url)
  cat("PASS private seed redirects blocked and stale validated status removed\n")
  db <- e$open_state(file.path(d,"scope"))
  normal <- e$read_config(config); normal$allow_external_report_downloads <- TRUE
  request <- tryCatch(e$polite_request(db,seed$canonical_url,normal,new.env(),seed$canonical_url,character()),error=identity)
  DBI::dbDisconnect(db)
  stopifnot(inherits(request,"error"),grepl("scope",conditionMessage(request)))
  cat("PASS seed redirect option does not widen normal crawl scope\n")
  strict <- cfg; strict$allow_seed_redirects <- FALSE
  jsonlite::write_json(strict,config,auto_unbox=TRUE,null="null"); e$write_csv(seed,path)
  # Strict mode uses a mock of the already tested request seam so fixture DNS
  # is not needed when public transport pinning is deliberately disabled.
  strict$allow_external_report_downloads <- TRUE
  jsonlite::write_json(strict,config,auto_unbox=TRUE,null="null")
  checked <- e$validate_seeds(path,out,1L,config)
  stopifnot(checked$validation_status=="failed",grepl("scope",checked$notes))
  cat("PASS strict redirect configuration retained\n")
  blank <- seed; blank$canonical_url <- ""; blank$validation_status <- "validated"
  e$write_csv(blank,path); checked <- e$validate_seeds(path,out,1L,config)
  stopifnot(checked$validation_status=="needs_resolution")
  cat("PASS unresolved seed cannot retain stale validated status\n")
}
run_seed_fixture()

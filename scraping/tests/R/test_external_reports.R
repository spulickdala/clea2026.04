root <- normalizePath(file.path(dirname(sub("^--file=", "", grep("^--file=", commandArgs(), value=TRUE)[1])), "../.."))
.libPaths(c(file.path(root,".r-library"),.libPaths()))
source(file.path(root,"src/R/crawler.R"))
stopifnot(report_download_link("https://cdn.example/12345.PDF","Download"),
          report_download_link("https://cdn.example/get?id=1","Annual Report 2011"),
          !report_download_link("https://cdn.example/news","Other archive report news"))
# Actual address policy; the resolver is injected only for deterministic unit tests.
stopifnot(length(public_request_addresses("https://cdn.example/report", resolver=function(host) "93.184.216.34"))==1L)
unsafe <- c("http://127.0.0.1/x", "http://[::1]/x", "http://169.254.169.254/x", "file:///etc/passwd", "http://user:pass@cdn.example/x", "http://localhost/x")
for (u in unsafe) stopifnot(inherits(tryCatch(public_request_addresses(u,resolver=function(host) "127.0.0.1"),error=identity),"error"))
for (ip in c("10.0.0.1","172.16.0.1","192.168.1.1","100.64.0.1","192.0.2.1","224.0.0.1","::ffff:127.0.0.1","2001:db8::1","fd00::1"))
  stopifnot(inherits(tryCatch(public_request_addresses("https://cdn.example/x",resolver=function(host) ip),error=identity),"error"))
stopifnot(inherits(tryCatch(public_request_addresses("https://cdn.example/x",resolver=function(host) c("93.184.216.34","127.0.0.1")),error=identity),"error"))
cat("PASS public-only DNS, mixed answers, credentials and non-HTTP rejected\n")
failure_dir <- tempfile("external-failure-",tmpdir=Sys.getenv("TMPDIR"))
failure_db <- open_state(failure_dir)
failure_seed <- seed_row("Shire of Example","NSW","https://example.org/","SYNTHETIC TEST")
save_failed_candidate(failure_db,failure_seed,data.frame(url="https://cdn.example/opaque",label="Download",source="https://cdn.example/viewer",external_depth=1L),"synthetic document failure")
stopifnot(nrow(DBI::dbGetQuery(failure_db,"SELECT * FROM documents"))==1L)
DBI::dbDisconnect(failure_db)

run_external_fixture <- function() {
  d <- tempfile("external-reports-",tmpdir=Sys.getenv("TMPDIR")); dir.create(d)
  grDevices::pdf(file.path(d,"annual.pdf")); graphics::plot.new(); graphics::text(.5,.5,"Shire of Example Annual Report 2010-11 FINAL"); grDevices::dev.off()
  system2("python3",c(shQuote(file.path(root,"tests/R/external_fixture_server.py")),shQuote(d)),wait=FALSE,stdout=file.path(d,"server.log"),stderr=file.path(d,"server.log"))
  for(i in 1:100) {if(file.exists(file.path(d,"port.txt"))) break; Sys.sleep(.05)}
  stopifnot(file.exists(file.path(d,"port.txt")))
  on.exit(tools::pskill(as.integer(readLines(file.path(d,"pid.txt"))),tools::SIGTERM),add=TRUE)
  port <- readLines(file.path(d,"port.txt")); base <- paste0("http://council.test:",port,"/")
  seed <- seed_row("Shire of Example","NSW",base,"SYNTHETIC TEST"); seed$validation_status <- "validated"
  seeds <- file.path(d,"seeds.csv"); write_csv(seed,seeds)
  cfg <- jsonlite::fromJSON(file.path(root,"crawler_config.json")); cfg$user_agent <- "SyntheticFixture/1.0"; cfg$respect_robots <- FALSE
  cfg$delay_seconds <- 0; cfg$max_retries <- 0; cfg$allow_external_report_downloads <- TRUE
  cfg$max_external_document_depth <- 1L; cfg$max_external_documents_per_council <- 20L
  cfg$max_external_download_bytes_per_council <- 1048576
  path <- file.path(d,"config.json"); jsonlite::write_json(cfg,path,auto_unbox=TRUE,null="null")
  # Test-only transport seam: requests still execute using real curl DNS pinning,
  # Host headers and redirects; only these three fictional hosts map to loopback.
  original <- public_request_addresses
  assign("public_request_addresses",function(url, ...) {
    host <- httr2::url_parse(url)$hostname
    if(host %in% c("council.test","cdn.test","second.test")) {
      original(url,resolver=function(host) "93.184.216.34")
      return("127.0.0.1")
    }
    original(url,...)
  },envir=.GlobalEnv)
  on.exit(assign("public_request_addresses",original,envir=.GlobalEnv),add=TRUE)
  out <- file.path(d,"output")
  crawl_registry(seeds,path,out,councils=seed$council_id,max_pages=30L)
  m <- read.csv(file.path(out,"report_manifest.csv"),colClasses="character")
  stopifnot(any(grepl("/download\\?id=annual",m$discovered_url)&nzchar(m$local_path)))
  stopifnot(any(grepl("/content\\?id=financial",m$discovered_url)&nzchar(m$local_path)))
  stopifnot(any(grepl("/redirect-report",m$discovered_url)&grepl("second.test",m$final_url)))
  counts <- jsonlite::fromJSON(file.path(d,"counts.json"))
  stopifnot(is.null(counts[["cdn.test/unrelated"]]),is.null(counts[["cdn.test/navigation"]]),is.null(counts[["127.0.0.1/secret.pdf"]]),is.null(counts[["cdn.test/loop?id=2"]]))
  stopifnot(any(grepl("non-public|Private",m$error)),any(grepl("depth",m$error)))
  stopifnot(any(grepl("/empty-viewer",m$discovered_url) & m$verification_status=="needs_review"))
  cat("PASS external extensionless PDF, bounded viewer and cross-host redirect with provenance\n")
  cat("PASS no unrelated CDN crawl; private redirect and viewer depth blocked\n")
  before <- counts[["cdn.test/download?id=annual"]]
  crawl_registry(seeds,path,out,councils=seed$council_id,max_pages=30L)
  after <- jsonlite::fromJSON(file.path(d,"counts.json"))
  stopifnot(identical(before,after[["cdn.test/download?id=annual"]]))
  stopifnot(identical(counts[["cdn.test/loop?id=1"]],after[["cdn.test/loop?id=1"]]))
  cat("PASS external PDF resume avoids repeat download\n")

  # An old scope cutoff must be retried once when this policy is enabled.
  legacy <- file.path(d,"legacy"); db <- open_state(legacy)
  queue_url(db,seed$council_id,base,home=base,allowed=character())
  DBI::dbExecute(db,"UPDATE frontier SET status='incomplete',error='Relevant link outside approved scope'")
  DBI::dbDisconnect(db)
  crawl_registry(seeds,path,legacy,councils=seed$council_id,max_pages=30L)
  old <- read.csv(file.path(legacy,"report_manifest.csv"),colClasses="character")
  stopifnot(any(nzchar(old$local_path)))
  cat("PASS previous outside-scope archive pages recovered automatically\n")

  small <- cfg; small$max_external_documents_per_council <- 1L
  small_path <- file.path(d,"small-config.json"); jsonlite::write_json(small,small_path,auto_unbox=TRUE,null="null")
  small_out <- file.path(d,"small")
  crawl_registry(seeds,small_path,small_out,councils=seed$council_id,max_pages=30L)
  small_manifest <- read.csv(file.path(small_out,"report_manifest.csv"),colClasses="character")
  stopifnot(any(grepl("count budget exhausted",small_manifest$error)))
  db <- open_state(small_out)
  n <- DBI::dbGetQuery(db,"SELECT count(*) AS n FROM frontier WHERE external_depth>=0")$n
  stopifnot(n==1L)
  DBI::dbDisconnect(db)
  cat("PASS persistent external-document count budget\n")

  exhausted <- file.path(d,"exhausted"); db <- open_state(exhausted)
  DBI::dbExecute(db,"INSERT INTO external_transfer(council_id,bytes) VALUES(?,?)",params=list(seed$council_id,cfg$max_external_download_bytes_per_council))
  DBI::dbDisconnect(db)
  before <- jsonlite::fromJSON(file.path(d,"counts.json"))[["cdn.test/download?id=annual"]]
  crawl_registry(seeds,path,exhausted,councils=seed$council_id,max_pages=30L)
  stopifnot(identical(before,jsonlite::fromJSON(file.path(d,"counts.json"))[["cdn.test/download?id=annual"]]))
  exhausted_m <- read.csv(file.path(exhausted,"report_manifest.csv"),colClasses="character")
  stopifnot(any(grepl("byte budget exhausted",exhausted_m$error)))
  cat("PASS persisted byte budget blocks HTTP before a request\n")
  tiny <- read_config(path); tiny$max_external_download_bytes_per_council <- 32L
  db <- open_state(file.path(d,"oversize"))
  oversized <- tryCatch(polite_request(db,paste0("http://cdn.test:",port,"/download?id=annual"),tiny,new.env(),base,character(),council=seed$council_id,external_document=TRUE),error=identity)
  used <- DBI::dbGetQuery(db,"SELECT bytes FROM external_transfer WHERE council_id=?",params=list(seed$council_id))$bytes
  DBI::dbDisconnect(db)
  stopifnot(inherits(oversized,"error"),length(used)==1L,used>=32L)
  cat("PASS oversized/aborted transfer conservatively consumes reserved byte budget\n")
}
run_external_fixture()

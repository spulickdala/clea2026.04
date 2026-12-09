# Open this file in RStudio and click Source, or use Rscript runner.R.
# Default: validate the full registry, then crawl all validated councils.
# One batch of up to 250 frontier items per council; re-Source to continue.
# To load functions only: options(council.runner.autorun = FALSE) before Source.
.runner_path <- local({
  paths <- unlist(lapply(sys.frames(), function(frame) get0("ofile", envir=frame, inherits=FALSE)), use.names=FALSE)
  paths <- c(rev(paths), sub("^--file=", "", grep("^--file=", commandArgs(), value=TRUE)),
             "runner.R", "scraping/runner.R", "fogo/scraping/runner.R")
  for (p in paths) if (basename(p) == "runner.R" && file.exists(p)) return(normalizePath(p))
  stop("Source runner.R using its full path.")
})
source(file.path(dirname(.runner_path), "crawl_council_reports.R"), local=TRUE)

run_council_pilot <- function(council = "nsw-albury-city-council",
                              seeds_path = "data/lgas/council_seeds.csv",
                              config_path = "crawler_config.local.json",
                              output_dir = "data/crawl-r",
                              max_batches = 3L, max_pages = 20L) {
  for (n in list(max_batches, max_pages))
    if (length(n)!=1L || !is.numeric(n) || !is.finite(n) || n<1 || n!=floor(n)) stop("Batch and page budgets must be positive integers")
  output_dir <- resolve_path(output_dir)
  config_path <- resolve_path(config_path)
  config <- read_config(config_path) # Never overwrite the user's settings.
  seeds <- read_registry(resolve_path(seeds_path))
  selected <- seeds[seeds$council_id == council,,drop=FALSE]
  if (nrow(selected)!=1L) stop("Select exactly one known council ID: ", council)
  if (!nzchar(selected$canonical_url) || selected$validation_status == "needs_resolution") stop("Resolve this council seed first")
  # Explicit, observed correction only. Do not trust arbitrary cross-host redirects.
  # Preserve seed_url as the literal directory evidence.
  if (council == "nsw-albury-city-council" && selected$canonical_url == "http://www.alburycity.nsw.gov.au/") {
    selected$canonical_url <- "https://www.alburycity.nsw.gov.au/"
    selected$validation_status <- "unvalidated"
    message("Using observed HTTPS destination for Albury; validating it before crawling.")
  }
  dir.create(output_dir, recursive=TRUE, showWarnings=FALSE)
  # Albury's official annual/financial archive links directly to this council
  # document host. Only add the old compatibility exception when unrestricted
  # public document downloads are disabled; otherwise leave HTML host scope alone.
  if (council == "nsw-albury-city-council" && !isTRUE(config$allow_external_report_downloads)) {
    config$allowed_external_hosts <- unique(c(unlist(config$allowed_external_hosts), "eservice.alburycity.nsw.gov.au"))
    config_path <- file.path(output_dir,"runner_config.json")
    jsonlite::write_json(config,config_path,auto_unbox=TRUE,pretty=TRUE,null="null")
  }
  input <- file.path(output_dir,"runner_seed_candidate.csv")
  validated <- file.path(output_dir,"runner_seed_validated.csv")
  write_csv(selected,input)
  selected <- run_council_reports("validate-seeds", seeds=input, output=validated,
                                  config=config_path, limit=1L)
  if (selected$validation_status != "validated")
    stop("Seed validation failed for ", council, ": ", selected$notes)
  # Revisit archive pages previously cut short by the now-approved host.
  if (council == "nsw-albury-city-council" && file.exists(file.path(output_dir,"crawl_state.sqlite"))) {
    db <- open_state(output_dir)
    tryCatch(DBI::dbExecute(db,"UPDATE frontier SET status='queued',error='' WHERE council_id=? AND url IN (?,?)",
      params=list(council,
        "https://www.alburycity.nsw.gov.au/council/publications-and-updates/reports/annual-reports",
        "https://www.alburycity.nsw.gov.au/council/publications-and-updates/reports/financial-reports")),
      finally=DBI::dbDisconnect(db))
  }
  frontier <- data.frame()
  for (batch in seq_len(max_batches)) {
    message("Crawling ", council, ": batch ", batch, "/", max_batches, " (up to ", max_pages, " frontier items)")
    run_council_reports("crawl", seeds=validated, config=config_path,
      output_dir=output_dir, council=council, start_year=2010L,
      max_pages=max_pages, retry_failed=TRUE)
    db <- open_state(output_dir)
    frontier <- tryCatch(DBI::dbGetQuery(db,"SELECT url,status,error,last_status FROM frontier WHERE council_id=?",params=list(council)),
                         finally=DBI::dbDisconnect(db))
    print(table(frontier$status))
    if (!any(frontier$status == "queued")) break
  }
  manifest <- utils::read.csv(file.path(output_dir,"report_manifest.csv"), stringsAsFactors=FALSE, colClasses="character")
  manifest <- manifest[manifest$council_id == council,,drop=FALSE]
  downloaded <- unique(manifest[nzchar(manifest$local_path),c("local_path","sha256"),drop=FALSE])
  valid <- vapply(seq_len(nrow(downloaded)), function(i) {
    p <- file.path(output_dir,downloaded$local_path[i])
    file.exists(p) && identical(digest::digest(file=p,algo="sha256"),downloaded$sha256[i]) &&
      tryCatch(pdftools::pdf_info(p)$pages > 0, error=function(e) FALSE)
  }, logical(1))
  summary <- list(council_id=council, batches=batch, max_pages_per_batch=max_pages,
    valid_pdf_files=sum(valid), manifest_rows=nrow(manifest),
    verified_rows=sum(manifest$verification_status == "verified"),
    frontier_status=as.list(table(frontier$status)),
    complete_discovery=!any(frontier$status %in% c("queued","failed","incomplete")),
    output_dir=output_dir, checked_at=format(Sys.time(),tz="UTC",usetz=TRUE))
  write_csv(frontier,file.path(output_dir,"runner_frontier.csv"))
  jsonlite::write_json(summary,file.path(output_dir,"runner_summary.json"),auto_unbox=TRUE,pretty=TRUE)
  print(summary)
  if (!sum(valid)) stop("No valid PDF downloaded. Inspect runner_frontier.csv; a clean crawl exit alone is not success.")
  if (!summary$complete_discovery) message("PDF download works; discovery remains incomplete. Review runner_frontier.csv and review_queue.csv.")
  invisible(summary)
}

run_all_councils <- function(seeds_path = "data/lgas/council_seeds.csv",
                             config_path = "crawler_config.local.json",
                             registry_dir = "data/lgas",
                             output_dir = "data/crawl-r-national",
                             revalidate = TRUE, max_batches = 1L, max_pages = 250L) {
  for (n in list(max_batches,max_pages))
    if (length(n)!=1L || !is.numeric(n) || !is.finite(n) || n<1 || n!=floor(n)) stop("Batch and page budgets must be positive integers")
  if (!is.logical(revalidate) || length(revalidate)!=1L || is.na(revalidate)) stop("revalidate must be TRUE or FALSE")
  config_path <- resolve_path(config_path); read_config(config_path)
  registry_dir <- resolve_path(registry_dir); output_dir <- resolve_path(output_dir)
  if (dir.exists(file.path(output_dir,"r-crawler.lock"))) stop("Another crawler is using this output directory (or a stale lock needs review)")
  checked_path <- file.path(registry_dir,"council_seeds_checked.csv")
  ready_path <- file.path(registry_dir,"council_seeds_ready.csv")
  attention_path <- file.path(registry_dir,"council_seeds_needing_attention.csv")
  if (revalidate) {
    registry <- read_registry(resolve_path(seeds_path))
    if (!nrow(registry)) stop("Seed registry is empty")
    message("Validating ",nrow(registry)," candidate seeds; redirects follow the configured public-only policy.")
    checked <- run_council_reports("validate-seeds",seeds=resolve_path(seeds_path),
      output=checked_path,config=config_path,limit=nrow(registry))
  } else {
    if (!file.exists(checked_path)) stop("No checked registry exists; use revalidate=TRUE first")
    checked <- read_registry(checked_path)
  }
  selected <- checked$validation_status=="validated" & nzchar(checked$canonical_url)
  ready <- checked[selected,,drop=FALSE]; attention <- checked[!selected,,drop=FALSE]
  write_csv(ready,ready_path); write_csv(attention,attention_path)
  message("Ready: ",nrow(ready)," councils; needs attention: ",nrow(attention),". Failed/unresolved councils will not be crawled.")
  if (!nrow(ready)) stop("No validated councils; inspect ",attention_path)
  dir.create(output_dir,recursive=TRUE,showWarnings=FALSE)
  for (batch in seq_len(max_batches)) {
    message("All-council batch ",batch,"/",max_batches,": up to ",max_pages," frontier items per council")
    run_council_reports("crawl",seeds=ready_path,config=config_path,output_dir=output_dir,
      all=TRUE,start_year=2010L,max_pages=max_pages,retry_failed=TRUE)
    db <- open_state(output_dir)
    frontier <- tryCatch(DBI::dbGetQuery(db,"SELECT council_id,url,status,error,last_status FROM frontier"),finally=DBI::dbDisconnect(db))
    frontier <- frontier[frontier$council_id %in% ready$council_id,,drop=FALSE]
    if (!any(frontier$status=="queued")) break
  }
  manifest <- utils::read.csv(file.path(output_dir,"report_manifest.csv"),colClasses="character",stringsAsFactors=FALSE)
  manifest <- manifest[manifest$council_id %in% ready$council_id,,drop=FALSE]
  summary <- list(checked_councils=nrow(checked),ready_councils=nrow(ready),needs_attention=nrow(attention),
    batches=batch,max_pages_per_council_per_batch=max_pages,manifest_rows=nrow(manifest),
    downloaded_files=length(unique(manifest$local_path[nzchar(manifest$local_path)])),
    verified_rows=sum(manifest$verification_status=="verified"),frontier_status=as.list(table(frontier$status)),
    output_dir=output_dir,checked_at=format(Sys.time(),tz="UTC",usetz=TRUE))
  write_csv(frontier,file.path(output_dir,"runner_frontier.csv"))
  jsonlite::write_json(summary,file.path(output_dir,"runner_summary.json"),auto_unbox=TRUE,pretty=TRUE)
  print(summary)
  message("Batch finished, not proof of complete historical coverage. Inspect coverage.csv, review_queue.csv and the needs-attention registry.")
  invisible(summary)
}

if (isTRUE(getOption("council.runner.autorun", TRUE))) national_result <- run_all_councils()

seed_columns <- c("council_id","council_name","state_territory","lga_code","lga_code_year","seed_url","canonical_url","source_file","source_reference","active_from","active_to","predecessor_ids","successor_ids","validation_status","notes")
manifest_columns <- c("document_id","council_id","council_name","state_territory","period_label","period_start_year","period_end_year","report_type","document_status","verification_status","source_page_url","discovered_url","final_url","local_path","sha256","content_type","downloaded_at","evidence","error")
coverage_columns <- c("council_id","council_name","state_territory","period_end_year","report_type","status","document_ids","notes")
empty_table <- function(columns) setNames(as.data.frame(rep(list(character()), length(columns)), stringsAsFactors = FALSE), columns)
write_csv <- function(x, path) { dir.create(dirname(path), recursive = TRUE, showWarnings = FALSE); utils::write.csv(x, path, row.names = FALSE, na = "", fileEncoding = "UTF-8") }
slug <- function(x) { x <- tolower(iconv(x, to = "ASCII//TRANSLIT", sub = "")); x <- gsub("[^a-z0-9]+", "-", x); gsub("^-|-$", "", x) }
canonical_seed_url <- function(url) {
  value <- sub("\\|$", "", trimws(url))
  if (!nzchar(value) || grepl("\\s", value)) return("")
  tryCatch({
    p <- httr2::url_parse(value)
    if (!p$scheme %in% c("http", "https") || is.null(p$hostname) || !grepl("\\.", p$hostname) ||
        nzchar(p$username %||% "") || nzchar(p$password %||% "")) return("")
    p$scheme <- tolower(p$scheme); p$hostname <- tolower(p$hostname); p$fragment <- NULL
    if (!nzchar(p$path)) p$path <- "/"
    httr2::url_build(p)
  }, error = function(e) "")
}
seed_row <- function(name, state, url, file, ref = url, note = "", code = "") {
  x <- as.list(setNames(rep("", length(seed_columns)), seed_columns))
  x$council_id <- paste0(tolower(state), "-", slug(name)); x$council_name <- name; x$state_territory <- state
  x$seed_url <- url; x$canonical_url <- canonical_seed_url(url)
  x$source_file <- file; x$source_reference <- ref; x$lga_code <- code
  x$validation_status <- if (nzchar(x$canonical_url)) "unvalidated" else "needs_resolution"; x$notes <- note
  as.data.frame(x, stringsAsFactors = FALSE)
}
extract_seeds <- function(input_dir, output, supplement = NULL) {
  if (!requireNamespace("pdftools", quietly = TRUE)) stop("pdftools is required for PDF processing")
  if (!requireNamespace("xml2", quietly = TRUE)) stop("xml2 is required for HTML extraction")
  rows <- list(); audit <- list()
  files <- sort(list.files(input_dir, pattern = "\\.(html|pdf)$", full.names = TRUE, ignore.case = TRUE))
  if (!length(files)) stop("No source HTML/PDF files in ", input_dir)
  add <- function(name, state, url, file, ref = url, note = "", code = "") {
    name <- trimws(gsub("[[:space:]\u00a0]+", " ", name, perl = TRUE))
    if (!nzchar(name)) return(invisible(NULL))
    rows[[length(rows) + 1L]] <<- seed_row(name, state, url, basename(file), ref, note, code)
  }
  for (f in files) {
    before <- length(rows); b <- basename(f)
    if (grepl("\\.pdf$", b, ignore.case = TRUE)) {
      poppler <- "/opt/homebrew/bin/pdftotext"
      if (!file.exists(poppler)) poppler <- Sys.which("pdftotext")
      if (!nzchar(poppler)) stop("WA extraction requires Poppler pdftotext with expanded rectangle (-layout -x -2000 -y -2000 -W 6000 -H 6000)")
      lines <- suppressWarnings(system2(poppler, c("-layout", "-x", "-2000", "-y", "-2000", "-W", "6000", "-H", "6000", shQuote(f), "-"), stdout = TRUE, stderr = TRUE))
      if (!is.null(attr(lines, "status"))) stop("Expanded Poppler WA PDF extraction failed: ", paste(lines, collapse = " "))
      page <- 1L
      for (line in lines) {
        if (grepl("\f", line, fixed = TRUE)) page <- page + 1L
        hits <- gregexpr("(City of|Town of|Shire of)\\s{2,}(.+?)\\s{2,}\\(08\\)", line, perl = TRUE)[[1]]
        if (hits[1] < 0L) next
        for (j in seq_along(hits)) {
          segment <- substr(line, hits[j], if (j < length(hits)) hits[j + 1L] - 1L else nchar(line))
          g <- regmatches(segment, regexec("^(City of|Town of|Shire of)\\s{2,}(.+?)\\s{2,}\\(08\\)", segment, perl = TRUE))[[1]]
          if (!length(g)) next
          name <- paste(g[2], trimws(g[3]))
          u <- regmatches(segment, regexpr("https?://[^[:space:]]+", segment, perl = TRUE))
          if (!length(u)) u <- ""
          note <- if (name %in% c("Shire of Christmas Island", "Shire of Cocos (Keeling) Islands")) "External territory council in WA directory; historical coverage unverified" else ""
          if (nzchar(u) && !nzchar(canonical_seed_url(u))) note <- paste(note, "Unparseable PDF website, manual resolution required")
          add(name, "WA", u, f, paste0("page ", page), trimws(note))
        }
      }
    } else {
      doc <- xml2::read_html(f); anchors <- xml2::xml_find_all(doc, "//a[@href]")
      names <- trimws(gsub("\\s+", " ", xml2::xml_text(anchors)))
      urls <- xml2::xml_attr(anchors, "href")
      state <- if (grepl("NSW", b)) "NSW" else if (grepl("Vic", b)) "VIC" else if (grepl("Tasmania", b)) "TAS" else if (grepl("LGANT", b)) "NT" else if (grepl("South Australia", b)) "SA" else "QLD"
      if (state == "QLD") {
        text <- paste(readLines(f, warn = FALSE, encoding = "UTF-8"), collapse = "\n")
        m <- regexec("let matrixData = (\\{\\\"lgas\\\":\\[.*?\\]\\});", text)
        g <- regmatches(text, m)[[1]]
        if (length(g)) {
          data <- jsonlite::fromJSON(gsub("\\'", "'", g[2], fixed = TRUE), simplifyDataFrame = TRUE)$lgas
          for (i in seq_len(nrow(data))) add(data$name[i], "QLD", data$contact_url[i], f, paste0("matrixData lga_code=", data$lga_code[i]), code = "")
        } else {
          options <- xml2::xml_find_all(doc, "//option[contains(., 'Council')]")
          for (op in options) add(xml2::xml_text(op), "QLD", "", f, paste0("option=", xml2::xml_attr(op, "value")), "Embedded directory JSON unavailable; resolve manually")
        }
      } else if (state == "NSW") {
        for (a in xml2::xml_find_all(doc, "//td//a[starts-with(@href,'http')]")) {
          n <- trimws(xml2::xml_text(a)); if (grepl("\\b(Council|Shire|City|Municipality)\\b", n, ignore.case = TRUE))
            add(n, state, xml2::xml_attr(a, "href"), f, "table council link")
        }
      } else if (state == "VIC") {
        for (td in xml2::xml_find_all(doc, "//*[@id='table19340']//td")) {
          heading <- xml2::xml_find_first(td, ".//strong"); if (inherits(heading, "xml_missing")) next
          n <- trimws(xml2::xml_text(heading)); candidates <- xml2::xml_find_all(td, ".//a[starts-with(@href,'http')]")
          match <- candidates[trimws(xml2::xml_text(candidates)) == n]
          u <- if (length(match)) xml2::xml_attr(match[[1]], "href") else ""
          add(n, state, u, f, "table19340 cell", if (!nzchar(u)) "Website link absent in cell" else "")
        }
      } else if (state == "TAS") {
        area <- xml2::xml_find_first(doc, "//*[@id='content_container_323698']")
        ps <- xml2::xml_find_all(area, ".//p")
        for (j in seq_along(ps)) if (grepl("Click on the following council names", xml2::xml_text(ps[[j]]), fixed = TRUE) && j < length(ps)) {
          for (a in xml2::xml_find_all(ps[[j + 1L]], ".//a[starts-with(@href,'http')]")) add(trimws(xml2::xml_text(a)), state, xml2::xml_attr(a, "href"), f, "council links paragraph")
        }
      } else if (state == "NT") {
        boxes <- xml2::xml_find_all(doc, "//*[contains(concat(' ',normalize-space(@class),' '),' elementor-image-box-wrapper ')]")
        for (box in boxes) {
          a <- xml2::xml_find_first(box, ".//*[contains(concat(' ',normalize-space(@class),' '),' elementor-image-box-title ')]//a[@href]")
          if (!inherits(a, "xml_missing")) add(trimws(xml2::xml_text(a)), state, xml2::xml_attr(a, "href"), f, "member image box title")
        }
      } else if (state == "SA") {
        items <- xml2::xml_find_all(doc, "//li[contains(concat(' ',normalize-space(@class),' '),' sacouncils-listing-item ')]")
        for (item in items) {
          a <- xml2::xml_find_first(item, ".//a[@href]"); if (inherits(a, "xml_missing")) next
          n <- trimws(xml2::xml_text(a)); u <- xml2::xml_attr(a, "href")
          add(n, state, "", f, "sacouncils-listing-item", "Association directory detail link, not a council website; manual resolution required")
          audit[[length(audit) + 1L]] <- data.frame(source_file = b, extracted_rows = 0L, source_reference = u, notes = "Association directory URL; not a council seed", stringsAsFactors = FALSE)
        }
      }
    }
    audit[[length(audit) + 1L]] <- data.frame(source_file = b, extracted_rows = length(rows) - before, source_reference = "", notes = if (length(rows) == before) "No safely identifiable council rows" else "Local extraction only", stringsAsFactors = FALSE)
  }
  result <- if (length(rows)) do.call(rbind, rows) else empty_table(seed_columns)
  if (anyDuplicated(result$council_id)) {
    ids <- unique(result$council_id)
    result <- do.call(rbind, lapply(ids, function(id) {
      x <- result[result$council_id == id, , drop = FALSE]
      if (length(unique(x$seed_url[nzchar(x$seed_url)])) > 1) { x$notes[1] <- paste(x$notes[1], "Conflicting URLs in sources; review manually"); x$canonical_url[1] <- ""; x$validation_status[1] <- "needs_resolution" }
      x$source_reference[1] <- paste(unique(x$source_reference), collapse = ";")
      x$source_file[1] <- paste(unique(x$source_file), collapse = ";")
      x[1, , drop = FALSE]
    }))
  }
  if (!is.null(supplement)) {
    extra <- utils::read.csv(supplement, colClasses = "character", na.strings = character(), check.names = FALSE)
    if (!identical(names(extra), seed_columns)) stop("Supplement must use exact seed CSV columns")
    if (anyDuplicated(extra$council_id)) stop("Duplicate supplement council ID")
    for (j in seq_len(nrow(extra))) {
      row <- extra[j, , drop = FALSE]
      if (!nzchar(row$council_id) || row$council_id != paste0(tolower(row$state_territory), "-", slug(row$council_name))) stop("Supplement council ID/name mismatch")
      if (!nzchar(row$source_file) || !nzchar(row$source_reference)) stop("Supplement provenance required")
      canon <- canonical_seed_url(row$seed_url)
      if (nzchar(row$seed_url) && !nzchar(canon)) stop("Invalid supplement URL")
      row$canonical_url <- canon
      row$validation_status <- if (nzchar(canon)) "unvalidated" else "needs_resolution"
      old <- which(result$council_id == row$council_id)
      if (length(old)) {
        if (result$council_name[old] != row$council_name || result$state_territory[old] != row$state_territory) stop("Conflicting supplement identity")
        if (nzchar(result$canonical_url[old]) && nzchar(canon) && result$canonical_url[old] != canon) stop("Conflicting supplement URL")
        if (nzchar(canon)) {
          if (nzchar(result$seed_url[old]) && !nzchar(result$canonical_url[old]))
            result$notes[old] <- paste(result$notes[old], "Original unresolved seed URL:", result$seed_url[old])
          result$seed_url[old] <- row$seed_url; result$canonical_url[old] <- canon
          result$validation_status[old] <- "unvalidated"
        }
        for (field in c("source_file", "source_reference"))
          result[[field]][old] <- paste(unique(c(result[[field]][old], row[[field]])), collapse = ";")
        result$notes[old] <- paste(result$notes[old], row$notes, "Supplement requires opt-in validation")
      } else result <- rbind(result, row)
      audit[[length(audit) + 1L]] <- data.frame(source_file = row$source_file,
        extracted_rows = 1L, source_reference = row$source_reference,
        notes = "Manual supplement; unvalidated", stringsAsFactors = FALSE)
    }
  }
  result <- result[order(result$council_id), seed_columns, drop = FALSE]; rownames(result) <- NULL
  write_csv(result, output); write_csv(do.call(rbind, audit), sub("\\.csv$", "_audit.csv", output))
  result
}

classify_document <- function(label, text, council) {
  front <- substr(text, 1, 1400)
  normalize <- function(x) gsub("[^a-z0-9]+", " ", tolower(iconv(x, to = "ASCII//TRANSLIT", sub = "")))
  council_found <- nzchar(council) && grepl(trimws(normalize(council)), normalize(substr(text, 1, 3000)), fixed = TRUE)
  # Reporting-period evidence is taken from the PDF cover, never a link or a
  # comparative-year statement buried in later pages.
  primary <- substr(front, 1, 900)
  period <- regmatches(primary, regexpr("20[0-9]{2}\\s*[-–−/]\\s*(?:20)?[0-9]{2}", primary, perl = TRUE))
  if (!length(period) || !nzchar(period)) {
    cover <- regmatches(primary, regexpr("(?:annual\\s+report|financial\\s+(?:report|statements)|year ended)[^\\n]{0,60}20[0-9]{2}", primary, perl = TRUE, ignore.case = TRUE))
    period <- if (length(cover)) regmatches(cover, regexpr("20[0-9]{2}", cover)) else ""
  }
  period <- if (length(period)) trimws(period) else ""
  years <- regmatches(period, gregexpr("20[0-9]{2}|(?<=[-/–−])[0-9]{2}", period, perl = TRUE))[[1]]
  end <- NA_integer_; start <- NA_integer_
  if (length(years) >= 2) {
    start <- as.integer(years[1]); end <- as.integer(years[2])
    if (end < 100) end <- as.integer((start %/% 100) * 100 + end)
    if (end < start || end > start + 1) { end <- NA_integer_; start <- NA_integer_ }
  } else if (length(years) == 1) end <- as.integer(years[1])
  annual <- grepl("annual\\s+report", front, ignore.case = TRUE)
  financial <- grepl("financial\\s+(report|statements)", text, ignore.case = TRUE)
  heading_patterns <- c("statement of (comprehensive )?income", "statement of financial position", "cash flow statement|statement of cash flows")
  headings <- sum(vapply(heading_patterns, function(pattern) grepl(pattern, text, ignore.case = TRUE), logical(1)))
  rows <- strsplit(text, "\n", fixed = TRUE)[[1]]
  # Two line items with two numerical columns distinguish actual statements
  # from a contents page repeating headings without any accounts.
  numeric_rows <- sum(grepl("^[[:space:]]*[A-Za-z][A-Za-z /()_-]+[[:space:]]+[0-9][0-9,]*[[:space:]]+[0-9][0-9,]*", rows, perl = TRUE))
  substantive <- financial && headings >= 2 && numeric_rows >= 2
  types <- if (annual) "annual_report" else if (financial) "financial_report" else "unknown"
  if (annual && substantive) types <- c("annual_report", "financial_report")
  status_text <- paste(label, substr(front, 1, 1000))
  status <- if (grepl("\\bdraft\\b", status_text, ignore.case = TRUE)) "draft" else if (grepl("\\brevised\\b", status_text, ignore.case = TRUE)) "revised" else if (grepl("\\bfinal\\b", front, ignore.case = TRUE)) "final" else "unknown"
  approved <- status == "final" || status == "revised" && grepl("\\bfinal\\b", front, ignore.case = TRUE)
  list(year = end, start = start, period = period, types = types, status = status,
       verified = council_found && !is.na(end) && approved && (annual || substantive),
       evidence = paste("PDF cover period:", period, "council on PDF:", council_found,
                        "statement headings:", headings, "numerical rows:", numeric_rows,
                        "PDF final evidence:", grepl("\\bfinal\\b", front, ignore.case = TRUE)))
}

`%||%` <- function(a, b) if (is.null(a)) b else a
clean_url <- function(url) sub("#.*$", "", url)
origin <- function(url) {
  p <- httr2::url_parse(url)
  if (!p$scheme %in% c("http", "https") || !nzchar(p$hostname)) stop("Unsafe URL: ", url)
  paste0(p$scheme, "://", tolower(p$hostname), if (nzchar(p$port %||% "")) paste0(":", p$port) else "")
}
in_scope <- function(url, home, allowed = character()) {
  tryCatch({ p <- httr2::url_parse(url); length(url) == 1 &&
    p$scheme %in% c("http", "https") && !nzchar(p$username %||% "") &&
    (identical(origin(url), origin(home)) || tolower(p$hostname) %in% tolower(allowed)) }, error = function(e) FALSE)
}
read_registry <- function(path) {
  if (!file.exists(path)) stop("Seed registry does not exist: ", path)
  x <- utils::read.csv(path, colClasses = "character", na.strings = character(), check.names = FALSE, fileEncoding = "UTF-8")
  if (!identical(names(x), seed_columns) || anyDuplicated(x$council_id)) stop("Seed schema or IDs invalid")
  x
}
public_request_addresses <- function(url, resolver = function(host) curl::nslookup(host, multiple=TRUE)) {
  p <- tryCatch(httr2::url_parse(url), error=function(e) NULL)
  if (is.null(p) || !p$scheme %in% c("http","https") || !nzchar(p$hostname %||% "") ||
      nzchar(p$username %||% "") || nzchar(p$password %||% "")) stop("Unsafe public document URL: ",url)
  host <- tolower(gsub("^\\[|\\]$", "", p$hostname))
  if (host == "localhost" || grepl("\\.(localhost|local|internal)$",host)) stop("Private/local destination rejected: ",url)
  literal <- suppressWarnings(ipaddress::ip_address(host))
  addresses <- if (!is.na(literal)) host else resolver(host)
  ips <- suppressWarnings(ipaddress::ip_address(addresses))
  if (!length(ips) || anyNA(ips) || any(!ipaddress::is_global(ips) | ipaddress::is_multicast(ips)))
    stop("Private or non-public destination rejected: ",url)
  unique(as.character(ips))
}
report_download_link <- function(url, label="") {
  grepl("\\.pdf(?:$|[?#])",url,ignore.case=TRUE,perl=TRUE) ||
    grepl("annual[ _-]*report|financial[ _-]*(report|statement)|financials|RecordURI|DocumentViewer|[?&](DocID|documentId)=",paste(url,label),ignore.case=TRUE,perl=TRUE)
}
read_config <- function(path, user_agent = NULL) {
  if (!file.exists(path)) stop("Config does not exist: ", path)
  x <- jsonlite::fromJSON(path)
  x$allow_external_report_downloads <- x$allow_external_report_downloads %||% FALSE
  x$allow_seed_redirects <- x$allow_seed_redirects %||% FALSE
  if (!is.logical(x$allow_seed_redirects) || length(x$allow_seed_redirects)!=1L || is.na(x$allow_seed_redirects)) stop("Invalid allow_seed_redirects")
  x$max_external_document_depth <- x$max_external_document_depth %||% 2L
  x$max_external_documents_per_council <- x$max_external_documents_per_council %||% 100L
  x$max_external_download_bytes_per_council <- x$max_external_download_bytes_per_council %||% 524288000
  if (!is.logical(x$allow_external_report_downloads) || length(x$allow_external_report_downloads)!=1L || is.na(x$allow_external_report_downloads)) stop("Invalid allow_external_report_downloads")
  for (key in c("max_external_document_depth","max_external_documents_per_council","max_external_download_bytes_per_council")) {
    value <- x[[key]]
    if (length(value)!=1L || !is.numeric(value) || !is.finite(value) || value < if(key=="max_external_document_depth") 0 else 1 || value!=floor(value)) stop("Invalid config field: ",key)
  }
  if (!is.null(user_agent)) x$user_agent <- user_agent
  numeric_fields <- c("start_year", "delay_seconds", "timeout_seconds", "max_retries", "backoff_seconds",
    "max_pages_per_council", "max_depth", "max_file_bytes", "max_sitemap_depth")
  for (key in numeric_fields) {
    value <- x[[key]]
    if (length(value) != 1L || !is.numeric(value) || !is.finite(value) ||
        value < if (key %in% c("delay_seconds", "max_retries", "backoff_seconds", "max_depth", "max_sitemap_depth")) 0 else 1 ||
        key %in% c("start_year", "max_retries", "max_pages_per_council", "max_depth", "max_file_bytes", "max_sitemap_depth") && value != floor(value))
      stop("Invalid config field: ", key)
  }
  if (!is.null(x$end_year) && (length(x$end_year) != 1 || !is.numeric(x$end_year) ||
      !is.finite(x$end_year) || x$end_year < x$start_year || x$end_year != floor(x$end_year))) stop("Invalid end_year")
  if (length(x$user_agent) != 1 || !is.character(x$user_agent) || !nzchar(x$user_agent) ||
      !is.logical(x$respect_robots) || length(x$respect_robots) != 1 ||
      !is.logical(x$require_validated_seeds) || length(x$require_validated_seeds) != 1 ||
      is.null(x$allowed_external_hosts) || length(x$allowed_external_hosts) > 0 &&
      !is.character(unlist(x$allowed_external_hosts))) stop("Invalid config type")
  if (is.null(x$end_year)) x$end_year <- as.integer(format(Sys.Date(), "%Y"))
  if (!nzchar(x$user_agent) || grepl("configure a contact", x$user_agent, fixed = TRUE)) stop("Set a descriptive user_agent with a contact before crawling")
  x
}
open_state <- function(output) {
  dir.create(output, recursive = TRUE, showWarnings = FALSE)
  database <- file.path(output, "crawl_state.sqlite")
  db <- DBI::dbConnect(RSQLite::SQLite(), database)
  tables <- DBI::dbListTables(db)
  if (length(tables) && !"r_crawler_meta" %in% tables) {
    DBI::dbDisconnect(db); stop("Existing crawl_state.sqlite is not an R crawler database; use a separate output directory")
  }
  if ("r_crawler_meta" %in% tables && DBI::dbGetQuery(db, "SELECT owner FROM r_crawler_meta LIMIT 1")$owner != "r") {
    DBI::dbDisconnect(db); stop("Foreign crawler state; output directory must be R-only")
  }
  DBI::dbExecute(db, "CREATE TABLE IF NOT EXISTS r_crawler_meta (owner TEXT NOT NULL)")
  if (!length(tables)) DBI::dbExecute(db, "INSERT INTO r_crawler_meta(owner) VALUES('r')")
  DBI::dbExecute(db, "CREATE TABLE IF NOT EXISTS frontier (council_id TEXT NOT NULL, url TEXT NOT NULL, source TEXT, label TEXT, depth INTEGER, status TEXT DEFAULT 'queued', error TEXT DEFAULT '', final_url TEXT DEFAULT '', last_status INTEGER, PRIMARY KEY(council_id,url))")
  DBI::dbExecute(db, "CREATE TABLE IF NOT EXISTS documents (document_id TEXT PRIMARY KEY, council_id TEXT, council_name TEXT, state_territory TEXT, period_label TEXT, period_start_year TEXT, period_end_year TEXT, report_type TEXT, document_status TEXT, verification_status TEXT, source_page_url TEXT, discovered_url TEXT, final_url TEXT, local_path TEXT, sha256 TEXT, content_type TEXT, downloaded_at TEXT, evidence TEXT, error TEXT)")
  DBI::dbExecute(db, "CREATE TABLE IF NOT EXISTS host_timing (host TEXT PRIMARY KEY, last_request REAL)")
  DBI::dbExecute(db, "CREATE TABLE IF NOT EXISTS link_sources (council_id TEXT, url TEXT, source TEXT, label TEXT, PRIMARY KEY(council_id,url,source))")
  DBI::dbExecute(db, "CREATE TABLE IF NOT EXISTS request_attempts (council_id TEXT, url TEXT, attempted_at TEXT, http_status INTEGER, error TEXT, hop INTEGER)")
  DBI::dbExecute(db, "CREATE TABLE IF NOT EXISTS redirects (council_id TEXT, from_url TEXT, to_url TEXT, http_status INTEGER)")
  if (!"external_depth" %in% DBI::dbListFields(db,"frontier"))
    DBI::dbExecute(db,"ALTER TABLE frontier ADD COLUMN external_depth INTEGER NOT NULL DEFAULT -1")
  DBI::dbExecute(db,"CREATE TABLE IF NOT EXISTS external_transfer (council_id TEXT PRIMARY KEY, bytes REAL NOT NULL DEFAULT 0)")
  DBI::dbExecute(db,"CREATE TABLE IF NOT EXISTS external_policy_state (council_id TEXT PRIMARY KEY, signature TEXT NOT NULL)")
  db
}
queue_url <- function(db, council, url, source = "", label = "", depth = 0L, home, allowed,
                      config = NULL, external_depth = NULL) {
  url <- clean_url(url)
  external <- !in_scope(url, home, allowed) || !is.null(external_depth) && external_depth >= 0L
  ed <- -1L
  if (external) {
    if (!isTRUE(config$allow_external_report_downloads)) return(FALSE)
    if (is.null(external_depth) && !report_download_link(url,label)) return(FALSE)
    ed <- external_depth %||% 0L
    if (ed > config$max_external_document_depth) return(structure(FALSE,reason="External document viewer depth exhausted"))
    # This is syntax-only; public DNS is validated and pinned immediately before
    # every request. Never resolve many links merely to populate the frontier.
    p <- tryCatch(httr2::url_parse(url),error=function(e) NULL)
    if (is.null(p) || !p$scheme %in% c("http","https") || nzchar(p$username %||% "") || nzchar(p$password %||% "")) return(structure(FALSE,reason="Unsafe external document URL"))
    exists <- DBI::dbGetQuery(db,"SELECT 1 FROM frontier WHERE council_id=? AND url=?",params=list(council,url))
    count <- DBI::dbGetQuery(db,"SELECT count(*) AS n FROM frontier WHERE council_id=? AND external_depth>=0",params=list(council))$n
    if (!nrow(exists) && count >= config$max_external_documents_per_council) return(structure(FALSE,reason="External document count budget exhausted"))
  }
  DBI::dbExecute(db, "INSERT OR IGNORE INTO frontier(council_id,url,source,label,depth,external_depth) VALUES(?,?,?,?,?,?)", params = list(council, url, source, label, depth, ed))
  if (nzchar(source)) DBI::dbExecute(db, "INSERT OR IGNORE INTO link_sources(council_id,url,source,label) VALUES(?,?,?,?)", params = list(council, url, source, label))
  TRUE
}
retry_after_seconds <- function(header, now = Sys.time()) {
  if (is.null(header) || !nzchar(header)) return(NA_real_)
  seconds <- suppressWarnings(as.numeric(header))
  if (is.finite(seconds) && seconds >= 0) return(seconds)
  date <- suppressWarnings(as.POSIXct(strptime(header, "%a, %d %b %Y %H:%M:%S GMT", tz = "GMT")))
  if (is.na(date)) return(NA_real_)
  max(0, as.numeric(difftime(date, now, units = "secs")))
}
polite_request <- function(db, url, config, robots_cache, home, allowed, check_robots = TRUE, council = "", external_document = FALSE, seed_validation = FALSE) {
  for (hop in 0:5) {
    seed_redirects <- seed_validation && isTRUE(config$allow_seed_redirects)
    if (!in_scope(url, home, allowed) && !(isTRUE(config$allow_external_report_downloads) && external_document) && !seed_redirects) stop("Redirect out of approved scope: ", url)
    addresses <- if (isTRUE(config$allow_external_report_downloads) || seed_redirects) public_request_addresses(url) else NULL
    host <- origin(url)
    if (check_robots && isTRUE(config$respect_robots)) {
      if (is.null(robots_cache[[host]])) {
        r <- polite_request(db, paste0(host, "/robots.txt"), config, robots_cache, home, allowed, FALSE, council, external_document, seed_validation)
        if (r$status == 404) robots_cache[[host]] <- robotstxt::robotstxt(text = "")
        else if (r$status == 200 && length(r$body) <= 1048576) robots_cache[[host]] <- robotstxt::robotstxt(text = rawToChar(r$body))
        else stop("Robots unavailable for ", host, " (", r$status, ")")
      }
      p <- httr2::url_parse(url)
      target <- paste0(p$path %||% "/", if (length(p$query)) paste0("?", httr2::url_query_build(p$query)) else "")
      if (!isTRUE(robots_cache[[host]]$check(target, config$user_agent))) stop("Robots disallow: ", url)
    }
    result <- NULL
    for (attempt in seq_len(as.integer(config$max_retries) + 1L)) {
      remaining <- config$max_file_bytes
      if (external_document && isTRUE(config$allow_external_report_downloads)) {
        used <- DBI::dbGetQuery(db,"SELECT bytes FROM external_transfer WHERE council_id=?",params=list(council))$bytes
        remaining <- min(remaining,config$max_external_download_bytes_per_council - if(length(used)) used else 0)
        if (remaining <= 0) stop("External document byte budget exhausted")
      }
      last <- DBI::dbGetQuery(db, "SELECT last_request FROM host_timing WHERE host=?", params = list(host))
      if (nrow(last)) Sys.sleep(max(0, as.numeric(config$delay_seconds) - (as.numeric(Sys.time()) - last$last_request[1])))
      DBI::dbExecute(db, "INSERT OR REPLACE INTO host_timing(host,last_request) VALUES(?,?)", params = list(host, as.numeric(Sys.time())))
      req <- httr2::request(url) |>
        httr2::req_user_agent(config$user_agent) |>
        httr2::req_timeout(config$timeout_seconds) |>
        httr2::req_options(followlocation = FALSE, maxfilesize = as.numeric(remaining)) |>
        httr2::req_error(is_error = function(resp) FALSE)
      if (length(addresses)) {
        p <- httr2::url_parse(url)
        port <- p$port %||% if(p$scheme=="https") "443" else "80"
        if (!nzchar(port)) port <- if(p$scheme=="https") "443" else "80"
        address <- addresses[1]
        if (grepl(":",address,fixed=TRUE)) address <- paste0("[",address,"]")
        req <- httr2::req_options(req,proxy="",noproxy="*",fresh_connect=TRUE,forbid_reuse=TRUE,
          resolve=paste0(p$hostname,":",port,":",address))
      }
      metered <- external_document && isTRUE(config$allow_external_report_downloads)
      # Reserve the maximum response allocation before transport. An interrupted
      # transfer keeps its reservation because the exact received size is unknown.
      if (metered) DBI::dbExecute(db,"INSERT INTO external_transfer(council_id,bytes) VALUES(?,?) ON CONFLICT(council_id) DO UPDATE SET bytes=bytes+excluded.bytes",params=list(council,remaining))
      result <- tryCatch(httr2::req_perform(req), error = function(e) e)
      DBI::dbExecute(db, "INSERT INTO request_attempts(council_id,url,attempted_at,http_status,error,hop) VALUES(?,?,?,?,?,?)",
        params = list(council, url, format(Sys.time(), "%Y-%m-%dT%H:%M:%SZ", tz = "UTC"),
          if (inherits(result, "error")) NA_integer_ else httr2::resp_status(result),
          if (inherits(result, "error")) conditionMessage(result) else "", hop))
      if (!inherits(result,"error") && metered) {
        size <- if(!httr2::resp_has_body(result)) 0L else length(httr2::resp_body_raw(result))
        DBI::dbExecute(db,"UPDATE external_transfer SET bytes=bytes+? WHERE council_id=?",params=list(size-remaining,council))
        if (size > remaining) stop("External document byte budget exhausted")
      }
      if (!inherits(result, "error") && !httr2::resp_status(result) %in% c(429, 500:599)) break
      if (attempt <= config$max_retries) {
        retry_after <- if (!inherits(result, "error")) retry_after_seconds(httr2::resp_header(result, "retry-after")) else NA_real_
        wait <- max(if (is.na(retry_after)) 0 else retry_after, as.numeric(config$backoff_seconds) * 2^(attempt - 1L))
        if (wait > 60) stop("Retry-After exceeds bounded run wait; defer without early retry: ", ceiling(wait), " seconds")
        Sys.sleep(wait)
      }
    }
    if (inherits(result, "error")) stop(conditionMessage(result))
    status <- httr2::resp_status(result)
    if (status %in% c(301, 302, 303, 307, 308)) {
      loc <- httr2::resp_header(result, "location")
      if (is.null(loc)) stop("Redirect without Location")
      next_url <- clean_url(xml2::url_absolute(loc, url))
      DBI::dbExecute(db, "INSERT INTO redirects(council_id,from_url,to_url,http_status) VALUES(?,?,?,?)",
        params = list(council, url, next_url, status))
      url <- next_url; next
    }
    body <- if(!httr2::resp_has_body(result)) raw() else httr2::resp_body_raw(result)
    if (length(body) > config$max_file_bytes) stop("Response exceeds file budget")
    return(list(status = status, body = body, url = url, content_type = httr2::resp_header(result, "content-type") %||% "",
      external_document=external_document && !in_scope(url,home,allowed)))
  }
  stop("Too many redirects")
}

save_candidate <- function(db, council, item, response, output, config) {
  raw <- response$body; type <- response$content_type
  is_pdf <- length(raw) >= 5 && identical(raw[1:5], charToRaw("%PDF-"))
  if (!is_pdf && !grepl("pdf|msword|officedocument|octet-stream", type, ignore.case = TRUE) &&
      !grepl("\\.(pdf|docx?|xlsx?)(\\?|$)", item$url, ignore.case = TRUE)) return(FALSE)
  sha <- if (is_pdf) digest::digest(raw, algo = "sha256", serialize = FALSE) else ""
  path <- ""; error <- ""; text <- ""
  if (is_pdf) {
    report_dir <- file.path(output, "reports")
    dir.create(report_dir, recursive = TRUE, showWarnings = FALSE)
    tmp <- tempfile(".pdf-", tmpdir = report_dir, fileext = ".tmp")
    writeBin(raw, tmp)
    text <- tryCatch({ pdftools::pdf_info(tmp); paste(pdftools::pdf_text(tmp), collapse = "\n") }, error = function(e) { error <<- conditionMessage(e); "" })
    if (!nzchar(error)) {
      path <- file.path("reports", paste0(sha, ".pdf"))
      destination <- file.path(output, path)
      if (file.exists(destination) && !identical(digest::digest(file = destination, algo = "sha256"), sha)) unlink(destination)
      if (!file.exists(destination)) {
        if (!file.rename(tmp, destination)) stop("Atomic PDF move failed: ", destination)
      }
    }
    if (file.exists(tmp)) unlink(tmp)
  } else error <- "Unsupported document format: manual review"
  info <- classify_document(paste(item$label, item$url), text, council$council_name)
  if (grepl("\\bdraft\\b", item$label, ignore.case = TRUE)) info$status <- "draft"
  status <- if (!nzchar(error) && info$verified && nzchar(text)) "verified" else "needs_review"
  for (kind in info$types) {
    id <- digest::digest(paste(council$council_id, item$url, kind, sep = "|"), algo = "sha256", serialize = FALSE)
    values <- c(document_id = id, council_id = council$council_id, council_name = council$council_name,
                state_territory = council$state_territory, period_label = info$period,
                period_start_year = if (is.na(info$start)) "" else as.character(info$start),
                period_end_year = if (is.na(info$year)) "" else as.character(info$year),
                report_type = kind, document_status = info$status, verification_status = status,
                source_page_url = item$source, discovered_url = item$url, final_url = response$url,
                local_path = path, sha256 = sha, content_type = type,
                downloaded_at = format(Sys.time(), "%Y-%m-%dT%H:%M:%SZ", tz = "UTC"),
                evidence = info$evidence, error = error)
    DBI::dbExecute(db, paste0("INSERT OR REPLACE INTO documents (", paste(manifest_columns, collapse = ","), ") VALUES (", paste(rep("?", length(manifest_columns)), collapse = ","), ")"), params = unname(as.list(values[manifest_columns])))
  }
  TRUE
}

save_failed_candidate <- function(db, council, item, error) {
  label <- paste(item$label, item$url)
  if (!grepl("annual|financial|statement|\\.(pdf|docx?)(\\?|$)", label, ignore.case = TRUE) &&
      !isTRUE(item$external_depth >= 0L)) return(invisible(NULL))
  kind <- if (grepl("financial|statement", label, ignore.case = TRUE)) "financial_report" else if (grepl("annual", label, ignore.case = TRUE)) "annual_report" else "unknown"
  id <- digest::digest(paste(council$council_id, item$url, kind, sep = "|"), algo = "sha256", serialize = FALSE)
  values <- as.list(setNames(rep("", length(manifest_columns)), manifest_columns))
  values$document_id <- id; values$council_id <- council$council_id
  values$council_name <- council$council_name; values$state_territory <- council$state_territory
  values$report_type <- kind; values$document_status <- "unknown"
  values$verification_status <- "download_failed"; values$source_page_url <- item$source
  values$discovered_url <- item$url; values$evidence <- paste("Unfetched link:", item$label)
  values$error <- error
  DBI::dbExecute(db, paste0("INSERT OR REPLACE INTO documents (", paste(manifest_columns, collapse = ","), ") VALUES (", paste(rep("?", length(manifest_columns)), collapse = ","), ")"), params = unname(values[manifest_columns]))
}

export_manifest <- function(db, output) {
  x <- DBI::dbGetQuery(db, "SELECT * FROM documents ORDER BY council_id, period_end_year, document_id")
  if (nrow(x)) for (j in seq_len(nrow(x))) {
    src <- DBI::dbGetQuery(db, "SELECT source FROM link_sources WHERE council_id=? AND url=? ORDER BY source", params = list(x$council_id[j], x$discovered_url[j]))$source
    if (length(src)) x$source_page_url[j] <- paste(src, collapse = ";")
  }
  write_csv(x[, manifest_columns, drop = FALSE], file.path(output, "report_manifest.csv"))
  review <- x[x$verification_status != "verified", manifest_columns, drop = FALSE]
  write_csv(review, file.path(output, "review_queue.csv"))
}

crawl_registry <- function(seeds, config_path, output, councils = NULL, limit = NULL, all = FALSE,
                           max_pages = NULL, start_year = NULL, end_year = NULL,
                           retry_failed = FALSE, refresh = FALSE) {
  registry <- read_registry(seeds); config <- read_config(config_path)
  if (is.null(councils) && is.null(limit) && !isTRUE(all)) stop("Refusing unbounded crawl: specify --council, --limit or --all")
  if (!is.null(councils)) { if (!all(councils %in% registry$council_id)) stop("Unknown council ID"); registry <- registry[registry$council_id %in% councils, , drop = FALSE] }
  if (!is.null(limit)) registry <- head(registry, as.integer(limit))
  if (!nrow(registry)) stop("No selected councils")
  if (any(!nzchar(registry$canonical_url) | registry$validation_status == "needs_resolution")) stop("Unresolved council seed; resolve before crawling")
  if (any(grepl("/sa-councils/councils-listing/|/local-government-directory/", registry$canonical_url, ignore.case = TRUE)) ||
      any(grepl("^https?://(?:www\\.)?(?:lga\\.sa\\.gov\\.au|lgat\\.tas\\.gov\\.au|lgant\\.asn\\.au|viccouncils\\.asn\\.au)/", registry$canonical_url, ignore.case = TRUE, perl = TRUE)))
    stop("Association/government directory URLs are not approved council seeds")
  if (isTRUE(config$require_validated_seeds) && any(registry$validation_status != "validated")) stop("Selected seeds must be validated")
  if (is.null(max_pages)) max_pages <- config$max_pages_per_council
  if (length(max_pages) != 1 || !is.numeric(max_pages) || !is.finite(max_pages) || max_pages < 1 || max_pages != floor(max_pages)) stop("max-pages must be a positive integer")
  dir.create(output, recursive = TRUE, showWarnings = FALSE)
  lock <- file.path(output, "r-crawler.lock")
  if (!dir.create(lock, showWarnings = FALSE)) stop("Crawler already running or stale lock: ", lock)
  on.exit(unlink(lock, recursive = TRUE), add = TRUE)
  db <- open_state(output); on.exit(DBI::dbDisconnect(db), add = TRUE)
  cache <- new.env(parent = emptyenv())
  for (i in seq_len(nrow(registry))) {
    council <- registry[i, , drop = FALSE]; home <- council$canonical_url; allowed <- config$allowed_external_hosts %||% character()
    if (isTRUE(config$allow_external_report_downloads)) {
      signature <- paste("public-doc-v1",config$max_external_document_depth,config$max_external_documents_per_council,config$max_external_download_bytes_per_council,sep=":")
      previous <- DBI::dbGetQuery(db,"SELECT signature FROM external_policy_state WHERE council_id=?",params=list(council$council_id))$signature
      if (!length(previous) || previous != signature) {
        DBI::dbExecute(db,"UPDATE frontier SET status='queued',error='' WHERE council_id=? AND status='incomplete' AND (error='Relevant link outside approved scope' OR error LIKE 'External document%')",params=list(council$council_id))
        DBI::dbExecute(db,"INSERT OR REPLACE INTO external_policy_state(council_id,signature) VALUES(?,?)",params=list(council$council_id,signature))
      }
    }
    queue_url(db, council$council_id, home, home = home, allowed = allowed)
    DBI::dbExecute(db, "UPDATE frontier SET status='queued' WHERE council_id=? AND status='incomplete' AND error IN ('Link depth exhausted','Sitemap depth exhausted') AND depth < ?", params = list(council$council_id, config$max_depth))
    if (retry_failed) DBI::dbExecute(db, "UPDATE frontier SET status='queued' WHERE council_id=? AND status='failed'", params = list(council$council_id))
    if (refresh) DBI::dbExecute(db, "UPDATE frontier SET status='queued' WHERE council_id=?", params = list(council$council_id))
    broken <- DBI::dbGetQuery(db, "SELECT DISTINCT discovered_url,local_path,sha256 FROM documents WHERE council_id=? AND local_path!=''", params = list(council$council_id))
    for (j in seq_len(nrow(broken))) {
      p <- file.path(output, broken$local_path[j]); if (!file.exists(p) || !identical(digest::digest(file = p, algo = "sha256"), broken$sha256[j])) {
        DBI::dbExecute(db, "DELETE FROM documents WHERE council_id=? AND discovered_url=?", params = list(council$council_id, broken$discovered_url[j]))
        DBI::dbExecute(db, "UPDATE frontier SET status='queued' WHERE council_id=? AND url=?", params = list(council$council_id, broken$discovered_url[j]))
      }
    }
    processed <- 0L
    repeat {
      item <- DBI::dbGetQuery(db, "SELECT * FROM frontier WHERE council_id=? AND status='queued' ORDER BY CASE WHEN lower(label) LIKE '%annual%' OR lower(label) LIKE '%financial%' THEN 0 ELSE 1 END, depth, rowid LIMIT 1", params = list(council$council_id))
      if (!nrow(item) || processed >= max_pages) break
      item <- item[1, , drop = FALSE]; processed <- processed + 1L
      document_request <- item$external_depth >= 0L || isTRUE(config$allow_external_report_downloads) && report_download_link(item$url,item$label)
      result <- tryCatch(polite_request(db, item$url, config, cache, home, allowed, council = council$council_id, external_document=document_request), error = function(e) e)
      host <- origin(item$url)
      if (!is.null(cache[[host]]) && nrow(cache[[host]]$sitemap)) {
        if (config$max_depth > 0) for (map in cache[[host]]$sitemap$value) queue_url(db, council$council_id, map, item$url, "Sitemap", 0L, home, allowed)
        else DBI::dbExecute(db, "UPDATE frontier SET status='incomplete',error='Sitemap depth exhausted' WHERE council_id=? AND url=?", params = list(council$council_id, item$url))
      }
      if (inherits(result, "error")) {
        DBI::dbExecute(db, "UPDATE frontier SET status='failed',error=? WHERE council_id=? AND url=?", params = list(conditionMessage(result), council$council_id, item$url))
        DBI::dbExecute(db, "DELETE FROM documents WHERE council_id=? AND discovered_url=?", params = list(council$council_id, item$url))
        save_failed_candidate(db, council, item, conditionMessage(result))
        next
      }
      if (result$status != 200) {
        DBI::dbExecute(db, "UPDATE frontier SET status='failed',last_status=?,final_url=? WHERE council_id=? AND url=?", params = list(result$status, result$url, council$council_id, item$url))
        DBI::dbExecute(db, "DELETE FROM documents WHERE council_id=? AND discovered_url=?", params = list(council$council_id, item$url))
        save_failed_candidate(db, council, item, paste("HTTP", result$status))
        next
      }
      processed_ok <- tryCatch(DBI::dbWithTransaction(db, {
        DBI::dbExecute(db, "DELETE FROM documents WHERE council_id=? AND discovered_url=?", params = list(council$council_id, item$url))
        external_chain <- item$external_depth >= 0L || isTRUE(result$external_document)
        stored_document <- save_candidate(db, council, item, result, output, config)
        viewer_links <- 0L
        if (!stored_document && !external_chain && grepl("xml", result$content_type, ignore.case = TRUE) && length(result$body) <= 1048576) {
          sitemap <- tryCatch(xml2::read_xml(rawToChar(result$body)), error = function(e) NULL)
          if (!is.null(sitemap) && xml2::xml_name(xml2::xml_root(sitemap)) %in% c("urlset", "sitemapindex")) {
            index <- identical(xml2::xml_name(xml2::xml_root(sitemap)), "sitemapindex")
            if ((!index || item$depth < config$max_sitemap_depth) && item$depth < config$max_depth) {
              all_nodes <- xml2::xml_find_all(sitemap, "//*[local-name()='loc']")
              if (length(all_nodes) > config$max_pages_per_council)
                DBI::dbExecute(db, "UPDATE frontier SET status='incomplete',error='Sitemap entry budget exhausted' WHERE council_id=? AND url=?", params = list(council$council_id, item$url))
              nodes <- head(all_nodes, config$max_pages_per_council)
              for (node in nodes) {
                target <- trimws(xml2::xml_text(node))
                if (!queue_url(db, council$council_id, target, item$url,
                  if (index) "Sitemap index" else "Sitemap document", item$depth + 1L, home, allowed,config=config))
                  DBI::dbExecute(db, "UPDATE frontier SET status='incomplete',error='Sitemap target outside scope' WHERE council_id=? AND url=?", params = list(council$council_id, item$url))
              }
            } else DBI::dbExecute(db, "UPDATE frontier SET status='incomplete',error='Sitemap depth exhausted' WHERE council_id=? AND url=?", params = list(council$council_id, item$url))
          }
        } else if (!stored_document && grepl("html", result$content_type, ignore.case = TRUE)) {
          doc <- tryCatch(xml2::read_html(rawToChar(result$body)), error = function(e) NULL)
          if (!is.null(doc)) {
            links <- xml2::xml_find_all(doc, if(external_chain) "//a[@href] | //iframe[@src] | //embed[@src] | //object[@data]" else "//a[@href]")
            for (link in links) {
              tag <- xml2::xml_name(link)
              href <- xml2::xml_attr(link, if(tag=="object") "data" else if(tag %in% c("iframe","embed")) "src" else "href")
              label <- trimws(xml2::xml_text(link))
              if (external_chain) {
                if (tag=="a" && !report_download_link(href,label) && !grepl("download|document|[?&](id|file)=",paste(href,label),ignore.case=TRUE)) next
                if (!nzchar(label)) label <- item$label
              } else if (!grepl("report|financial|publication|governance|archive|sitemap|next|\\.pdf|statements", paste(href, label), ignore.case = TRUE)) next
              target <- tryCatch(xml2::url_absolute(href, result$url), error = function(e) "")
              if (!nzchar(target)) next
              viewer_links <- viewer_links+1L
              if (item$depth >= config$max_depth) {
                DBI::dbExecute(db, "UPDATE frontier SET status='incomplete',error='Link depth exhausted' WHERE council_id=? AND url=?", params = list(council$council_id, item$url))
                next
              }
              ed <- if(external_chain) max(0L,item$external_depth)+1L else NULL
              queued <- queue_url(db,council$council_id,target,result$url,label,item$depth+1L,home,allowed,config=config,external_depth=ed)
              if (!isTRUE(queued)) {
                reason <- attr(queued,"reason") %||% "Relevant link outside approved scope"
                DBI::dbExecute(db,"UPDATE frontier SET status='incomplete',error=? WHERE council_id=? AND url=?",params=list(reason,council$council_id,item$url))
                save_failed_candidate(db,council,data.frame(url=target,label=label,source=result$url),reason)
              }
            }
          }
        }
        if (external_chain && !stored_document && !viewer_links) {
          reason <- "External document viewer has no supported download link; manual review required"
          save_failed_candidate(db,council,item,reason)
          DBI::dbExecute(db,"UPDATE documents SET verification_status='needs_review',final_url=?,content_type=?,evidence='Fetched external viewer; no supported document link' WHERE council_id=? AND discovered_url=?",params=list(result$url,result$content_type,council$council_id,item$url))
          DBI::dbExecute(db,"UPDATE frontier SET status='incomplete',error=? WHERE council_id=? AND url=?",params=list(reason,council$council_id,item$url))
        }
        DBI::dbExecute(db, "UPDATE frontier SET status='done',last_status=?,final_url=? WHERE council_id=? AND url=? AND status='queued'", params = list(result$status, result$url, council$council_id, item$url))
        if (result$url != item$url && !external_chain) DBI::dbExecute(db, "INSERT OR IGNORE INTO frontier(council_id,url,source,label,depth,status,external_depth) VALUES(?,?,?,?,?,'done',?)", params = list(council$council_id, result$url, item$source, item$label, item$depth,-1L))
        TRUE
      }), error = function(e) e)
      if (inherits(processed_ok, "error")) {
        DBI::dbExecute(db, "UPDATE frontier SET status='failed',error=? WHERE council_id=? AND url=?", params = list(conditionMessage(processed_ok), council$council_id, item$url))
        save_failed_candidate(db, council, item, conditionMessage(processed_ok))
      }
    }
  }
  export_manifest(db, output)
  coverage_matrix(seeds, output, start_year %||% config$start_year, end_year %||% config$end_year)
  invisible(output)
}

coverage_matrix <- function(seeds, output, start_year = 2010L, end_year = as.integer(format(Sys.Date(), "%Y"))) {
  registry <- read_registry(seeds)
  if (start_year > end_year || start_year < 2010) stop("Invalid year range")
  dbpath <- file.path(output, "crawl_state.sqlite")
  db <- if (file.exists(dbpath)) open_state(output) else NULL
  if (!is.null(db)) on.exit(DBI::dbDisconnect(db), add = TRUE)
  docs <- if (!is.null(db)) DBI::dbGetQuery(db, "SELECT * FROM documents") else empty_table(manifest_columns)
  if (nrow(docs)) {
    paths <- unique(docs$local_path[docs$verification_status == "verified"])
    for (path in paths) {
      associated <- which(docs$local_path == path)
      full <- file.path(output, path)
      actual <- if (nzchar(path) && file.exists(full)) digest::digest(file = full, algo = "sha256") else ""
      if (!nzchar(actual) || !all(docs$sha256[associated] == actual))
        docs$verification_status[associated] <- "needs_review"
    }
  }
  frontier <- if (!is.null(db)) DBI::dbGetQuery(db, "SELECT * FROM frontier") else data.frame(council_id = character(), status = character(), depth = integer())
  entries <- vector("list", nrow(registry) * (end_year - start_year + 1L) * 2L); n <- 0L
  for (i in seq_len(nrow(registry))) for (year in seq.int(start_year, end_year)) for (kind in c("annual_report", "financial_report")) {
    council <- registry[i, ]; cdocs <- docs[docs$council_id == council$council_id & docs$period_end_year == as.character(year) & docs$report_type == kind, , drop = FALSE]
    f <- frontier[frontier$council_id == council$council_id, , drop = FALSE]
    verified <- cdocs[cdocs$verification_status == "verified" & cdocs$document_status %in% c("final", "revised"), , drop = FALSE]
    status <- "not_crawled"; ids <- ""; note <- ""
    if (nzchar(council$active_from) && suppressWarnings(as.integer(substr(council$active_from, 1, 4))) > year ||
        nzchar(council$active_to) && suppressWarnings(as.integer(substr(council$active_to, 1, 4))) < year) status <- "not_applicable"
    else if (nrow(verified)) {
      ids <- paste(verified$document_id, collapse = ";")
      counterpart <- if (kind == "annual_report") "financial_report" else "annual_report"
      status <- if (any(docs$council_id == council$council_id & docs$report_type == counterpart & docs$period_end_year == as.character(year) & docs$sha256 %in% verified$sha256 & docs$verification_status == "verified" & nzchar(docs$sha256))) "verified_combined" else "verified_standalone"
    } else if (nrow(cdocs)) { status <- "needs_review"; ids <- paste(cdocs$document_id, collapse = ";") }
    else if (any(docs$council_id == council$council_id & docs$period_end_year == "")) status <- "crawl_incomplete"
    else if (nrow(f)) {
      status <- if (any(f$status %in% c("queued", "incomplete"))) "crawl_incomplete" else if (any(f$status == "failed")) "blocked_or_failed" else "not_found"
    }
    if (!nzchar(council$canonical_url)) { status <- "not_crawled"; note <- "Unresolved seed; council website not known" }
    n <- n + 1L; entries[[n]] <- data.frame(council_id = council$council_id, council_name = council$council_name,
      state_territory = council$state_territory, period_end_year = as.character(year), report_type = kind,
      status = status, document_ids = ids, notes = note, stringsAsFactors = FALSE)
  }
  result <- if (n) do.call(rbind, entries) else empty_table(coverage_columns)
  write_csv(result[, coverage_columns, drop = FALSE], file.path(output, "coverage.csv"))
  result
}

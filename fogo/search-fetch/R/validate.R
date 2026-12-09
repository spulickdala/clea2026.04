# validate.R -- one validation function used by the merge step and the workbook builder.
# Returns a tibble: level (ERROR / WARN / INFO), lga, rule, detail.
blank <- function(x) is.na(x) | str_trim(x) == ""

validate_all <- function(results, events, master_lgas) {
  issues <- list()
  add <- function(level, lga, rule, detail = "") {
    issues[[length(issues) + 1]] <<- tibble(level = level, lga = lga, rule = rule, detail = detail)
  }
  year_of <- function(x) suppressWarnings(as.integer(str_extract(x, "(19|20)\\d{2}")))
  this_year <- as.integer(format(Sys.Date(), "%Y"))

  # coverage of the master list
  for (x in setdiff(master_lgas, results$lga)) add("INFO", x, "Not yet processed")
  for (x in setdiff(results$lga, master_lgas)) add("ERROR", x, "Not in master list")
  for (x in unique(results$lga[duplicated(results$lga)])) add("ERROR", x, "Duplicate results row")

  # shared evidence URLs (a state page reused for many councils is not council-specific evidence)
  url_counts <- results |> filter(!blank(primary_url)) |> count(primary_url)
  for (u in url_counts$primary_url[url_counts$n > 2])
    add("WARN", paste(results$lga[results$primary_url == u], collapse = "; "), "Primary URL shared by >2 councils", u)

  for (i in seq_len(nrow(results))) {
    r <- results[i, ]; L <- r$lga
    chk <- function(col, allowed) {
      v <- r[[col]]
      if (!blank(v) && !(v %in% allowed)) add("ERROR", L, paste("Bad", col), v)
    }
    chk("status", allowed_status); chk("confidence", allowed_conf); chk("coverage", allowed_cover)
    chk("date_precision", allowed_prec); chk("source_type", allowed_srctype); chk("evidence_method", allowed_method)

    if (blank(r$status)) { add("ERROR", L, "Missing status"); next }
    if (r$status != "Unknown" && blank(r$confidence)) add("ERROR", L, "Missing confidence")
    if (r$status != "Unknown" && blank(r$confidence_reason)) add("WARN", L, "Missing confidence reason")
    if (blank(r$date_checked)) add("WARN", L, "Missing date_checked")
    if (!blank(r$primary_url) && !str_starts(r$primary_url, "http")) add("ERROR", L, "Primary URL not http(s)", r$primary_url)

    for (col in c("year_started", "year_announced")) {
      v <- r[[col]]
      if (!blank(v) && (!str_detect(v, "^\\d{4}$") || as.integer(v) < 1990 || as.integer(v) > 2040))
        add("ERROR", L, paste("Implausible", col), v)
    }
    ys <- suppressWarnings(as.integer(r$year_started)); ya <- suppressWarnings(as.integer(r$year_announced))
    if (!is.na(ys) && ys > this_year) add("ERROR", L, "year_started is in the future", r$year_started)
    if (!is.na(ys) && !is.na(ya) && ya > ys) add("ERROR", L, "year_announced is after year_started", paste(ya, ">", ys))
    sy <- year_of(r$source_date)
    if (!is.na(ys) && !is.na(sy) && ys > sy && r$status == "Rolled out")
      add("WARN", L, "year_started is later than the source date", paste(ys, "vs source", sy))

    if (r$status %in% c("None found", "Unknown", "N/A - no council") && (!blank(r$year_started)))
      add("ERROR", L, "Status has no service but year_started is set", r$status)

    if (r$status == "Rolled out") {
      if (blank(r$primary_url))    add("ERROR", L, "Rolled out but no primary URL")
      if (blank(r$evidence_quote)) add("ERROR", L, "Rolled out but no evidence quote")
      if (blank(r$year_started))   add("WARN",  L, "Rolled out but year_started blank", "Timeline gap")
    }
    if (r$status == "Trial" && blank(r$primary_url)) add("ERROR", L, "Trial but no primary URL")
    if (r$status == "Announced") {
      if (blank(r$planned_start)) add("ERROR", L, "Announced but no planned_start")
      py <- year_of(r$planned_start)
      if (!is.na(py) && py < this_year) add("WARN", L, "Announced start year has passed (stale?)", r$planned_start)
    }
    if (r$status == "GO only" && blank(r$primary_url)) add("ERROR", L, "GO only but no primary URL")
    if (r$status == "None found" && blank(r$primary_url) && !identical(r$confidence, "Low"))
      add("WARN", L, "None found without an evidence URL should be Low confidence")

    if (identical(r$confidence, "High")) {
      if (!(r$source_type %in% c("Council site", "Council minutes", "Newsletter", "News"))) add("WARN", L, "High confidence without a council, newsletter or news source", r$source_type)
      if (r$source_type %in% c("Newsletter", "News") && blank(r$source_date)) add("ERROR", L, "High confidence from newsletter/news requires a source_date")
      if (!identical(r$evidence_method, "Page fetched")) add("ERROR", L, "High confidence requires a fetched page", r$evidence_method)
      if (blank(r$evidence_quote)) add("ERROR", L, "High confidence requires an evidence quote")
    }
    if (identical(r$source_type, "Council site") && !blank(r$primary_url) && !str_detect(r$primary_url, "\\.gov\\.au|\\.nsw\\.gov|\\.vic\\.gov|\\.qld\\.gov|\\.wa\\.gov|\\.sa\\.gov|\\.tas\\.gov|\\.nt\\.gov|\\.act\\.gov"))
      add("WARN", L, "Source type is Council site but the URL is not a .gov.au host", r$primary_url)
    if (!blank(r$evidence_quote) && nchar(r$evidence_quote) > 400) add("WARN", L, "Evidence quote is very long (keep it short and verbatim)")
    if (identical(r$evidence_method, "Search result only") && identical(r$confidence, "High")) add("ERROR", L, "Search-result-only evidence cannot be High")

    if (r$status == "Unknown") add("INFO", L, "Status Unknown", "Needs manual follow-up")
    if (identical(r$confidence, "Low")) add("INFO", L, "Low confidence", r$confidence_reason)
    if (identical(r$conflict_flag, "Y")) add("WARN", L, "Conflict flagged", r$notes)
  }

  if (nrow(events)) {
    dupe <- events |> count(lga, event_type, event_date) |> filter(n > 1)
    for (k in seq_len(nrow(dupe))) add("WARN", dupe$lga[k], "Duplicate event", paste(dupe$event_type[k], dupe$event_date[k]))
    for (i in seq_len(nrow(events))) {
      e <- events[i, ]
      if (!(e$lga %in% master_lgas)) add("ERROR", e$lga, "Event for council not in master list")
      if (!(e$event_type %in% allowed_event)) add("ERROR", e$lga, "Bad event_type", e$event_type)
      if (!(e$date_precision %in% allowed_prec)) add("ERROR", e$lga, "Bad event date_precision", e$date_precision)
      if (!blank(e$confidence) && !(e$confidence %in% allowed_conf)) add("ERROR", e$lga, "Bad event confidence", e$confidence)
      if (blank(e$source_url) || !str_starts(e$source_url, "http")) add("ERROR", e$lga, "Event without a valid source URL", e$event_type)
      if (!str_detect(e$event_date, "^\\d{4}(-\\d{2}(-\\d{2})?)?$")) add("ERROR", e$lga, "Event date must be YYYY, YYYY-MM or YYYY-MM-DD", e$event_date)
    }
  }

  out <- if (length(issues)) bind_rows(issues) else
    tibble(level = character(), lga = character(), rule = character(), detail = character())
  arrange(out, factor(level, c("ERROR", "WARN", "INFO")), lga)
}

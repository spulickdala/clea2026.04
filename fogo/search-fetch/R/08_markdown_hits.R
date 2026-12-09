# 08_markdown_hits.R
# Build a second, manually-constrained evidence source from the converted-markdown
# council documents in ./markdown, to validate the web-search results against.
#
# What it does
#   1. Maps each folder in ./markdown (e.g. "shire-of-west-arthur") to an LGA in
#      lga_to_sa4.csv, writes a review table, and applies any manual overrides.
#   2. Streams every .md file, SKIPPING base64 image lines, and finds lines that
#      match the detailed FOGO regex set (see `fogo_patterns` below).
#   3. For each hit line records the nearest heading, line number, which terms
#      matched, a snippet, and non-invasive date flags (years, month-year, FY and
#      "commenced/introduced/..." cue words near the hit). The date flags NEVER
#      filter hits out; they only help you spot start dates.
#
# Usage (run from the project root, where lga_to_sa4.csv lives)
#   Rscript R/08_markdown_hits.R                       # scan everything not cached
#   Rscript R/08_markdown_hits.R --force               # rescan everything
#   Rscript R/08_markdown_hits.R --folders=shire-of-west-arthur,city-of-nedlands
#   Rscript R/08_markdown_hits.R --dir=markdown --out=data
#   Rscript R/08_markdown_hits.R --map-only            # only (re)build the folder->LGA table
#
# Each folder's hits are cached in <out>/md_cache/, so a long run can be stopped and
# resumed, and fixing a folder->LGA mapping does NOT need a rescan.
#
# Outputs (in <out>, default data/)
#   md_folder_lga_map.csv  review table: folder, matched LGA, method, status (fix via overrides)
#   md_lga_overrides.csv   YOU edit this: folder,lga  (applied before everything else)
#   md_inventory.csv       one row per file: size, lines, image lines skipped, hits, doc title
#   md_hits.csv            one row per hit line (the main output)

suppressPackageStartupMessages({
  library(readr); library(dplyr); library(stringr); library(tidyr)
})
source("R/config.R")

# ---- settings you can tweak ---------------------------------------------------------------
md_max_hits_per_file <- 1500     # safety cap per file (flagged in md_inventory.csv)
md_snippet_chars     <- 300      # characters of context around the first match
md_context_lines     <- 2        # lines either side used for the date flags
md_max_line_chars    <- 20000    # longer lines are treated as embedded data and skipped

# ---- detailed FOGO regex set (named; a line can match several) ----------------------------
# All are case-insensitive. Edit/add patterns here; names appear in the `terms` column.
fogo_patterns <- c(
  fogo            = "\\bFOGO\\b|\\bFO[-/ ]GO\\b|\\bF\\.O\\.G\\.O\\b",
  food_organics   = "\\bfood\\s+organics?\\b",
  garden_organics = "\\bgarden\\s+organics?\\b|\\bGO\\s+(bin|service|collection)s?\\b",
  food_and_garden = "\\bfood\\s*(and|&|\\+|/)\\s*garden\\b|\\bgarden\\s*(and|&|\\+|/)\\s*food\\b",
  organics_service = "\\borganics?\\s+(collection|bin|service|kerbside|recycling|processing|diversion)s?\\b|\\bkerbside\\s+organics?\\b|\\bfour[- ]bin\\b|\\b4[- ]bin\\b",
  third_bin       = "\\bthird\\s+bin\\b|\\b3[- ]bin\\b|\\bthree[- ]bin\\b|\\b(green|lime|lime[- ]green)[- ]lid(ded)?\\s+bin\\b",
  food_scraps     = "\\bfood\\s+scraps?\\b|\\bkitchen\\s+(caddy|caddies|catcher|organics)\\b|\\bfood\\s+waste\\s+(collection|bin|service|recycling)\\b",
  mandate         = "\\b(organics|FOGO|food\\s+waste)\\s+(mandate|legislation|regulation)s?\\b|\\bwaste\\s+(and|&)\\s+resource\\s+recovery\\s+(act|strategy)\\b"
)
all_fogo_regex <- regex(paste0("(?:", paste(fogo_patterns, collapse = ")|(?:"), ")"), ignore_case = TRUE)
pattern_regexes <- lapply(fogo_patterns, regex, ignore_case = TRUE)

# ---- non-invasive date flags (never used to filter) ---------------------------------------
months_re   <- "(?:Jan(?:uary)?|Feb(?:ruary)?|Mar(?:ch)?|Apr(?:il)?|May|Jun(?:e)?|Jul(?:y)?|Aug(?:ust)?|Sep(?:t(?:ember)?)?|Oct(?:ober)?|Nov(?:ember)?|Dec(?:ember)?)"
re_year     <- regex("\\b(?:199\\d|20[0-3]\\d)\\b")
re_monthyr  <- regex(paste0("\\b", months_re, "\\.?\\s+(?:\\d{1,2},?\\s+)?(?:19|20)\\d{2}\\b"), ignore_case = TRUE)
re_fy       <- regex("\\b(?:19|20)\\d{2}\\s?[-/–]\\s?(?:\\d{2}|(?:19|20)\\d{2})\\b")
re_cues     <- regex("\\b(commenc\\w*|introduc\\w*|roll(?:ed|ing)?[- ]?out|rollout|launch\\w*|started|starts|starting|began|begin\\w*|implement\\w*|trial\\w*|pilot\\w*|will be|planned|expected)\\b", ignore_case = TRUE)

# ---- helpers --------------------------------------------------------------------------------
args <- commandArgs(trailingOnly = TRUE)
get_arg <- function(name, default = NULL) {
  hit <- str_subset(args, paste0("^--", name, "="))
  if (length(hit)) str_remove(hit[1], paste0("^--", name, "=")) else default
}
md_dir   <- get_arg("dir", "markdown")
out_dir  <- get_arg("out", "data")
force    <- "--force" %in% args
map_only <- "--map-only" %in% args
only_folders <- get_arg("folders", NULL)
if (!is.null(only_folders)) only_folders <- str_split(only_folders, ",")[[1]]

cache_dir <- file.path(out_dir, "md_cache")
dir.create(cache_dir, showWarnings = FALSE, recursive = TRUE)

# Normalise council names so "shire-of-west-arthur" and "West Arthur" collide.
norm_name <- function(x) {
  x |>
    str_to_lower() |>
    str_remove_all("\\((nsw|vic|qld|wa|sa|tas|nt|act)\\)") |>
    str_replace_all("[-_]+", " ") |>
    str_replace_all("[^a-z0-9 ]", " ") |>
    str_replace_all("\\b(shire|city|town|of|the|council|municipal|municipality|regional|rural|borough|aboriginal|corporation|authority|county)\\b", " ") |>
    str_squish()
}
safe_name <- function(x) str_replace_all(x, "[^A-Za-z0-9._-]", "_")

# ---- 1. folder -> LGA map --------------------------------------------------------------------
build_map <- function() {
  folders <- basename(list.dirs(md_dir, recursive = FALSE, full.names = TRUE))
  master  <- load_master() |> filter(!unincorporated) |> select(lga, state)
  master  <- master |> mutate(key = norm_name(lga))
  fold    <- tibble(folder = folders, key = norm_name(folders))

  exact <- fold |>
    left_join(master, by = "key", relationship = "many-to-many") |>
    group_by(folder) |>
    summarise(n_cand = sum(!is.na(lga)),
              cand = paste(na.omit(lga), collapse = " | "),
              lga = if (n_cand[1] == 1) lga[!is.na(lga)][1] else NA_character_,
              key = key[1], .groups = "drop")

  # fuzzy fallback for folders with no exact normalised match
  need <- exact$n_cand == 0
  fz_lga <- rep(NA_character_, nrow(exact)); fz_d <- rep(NA_real_, nrow(exact))
  if (any(need)) {
    d <- adist(exact$key[need], master$key)
    best <- apply(d, 1, which.min); mind <- apply(d, 1, min)
    ok <- mind <= 2
    fz_lga[need][ok] <- master$lga[best[ok]]; fz_d[need][ok] <- mind[ok]
  }
  map <- exact |>
    mutate(
      lga = coalesce(lga, fz_lga),
      method = case_when(
        n_cand == 1 ~ "exact",
        n_cand > 1  ~ "AMBIGUOUS",
        !is.na(fz_lga) ~ paste0("fuzzy(d=", fz_d, ")"),
        TRUE ~ "UNMATCHED"),
      candidates = if_else(n_cand > 1, cand, NA_character_)
    ) |> select(folder, lga, method, candidates)

  # manual overrides (folder,lga) win
  ov_path <- file.path(out_dir, "md_lga_overrides.csv")
  if (!file.exists(ov_path)) write_csv(tibble(folder = character(), lga = character()), ov_path)
  ov <- read_csv(ov_path, show_col_types = FALSE, col_types = cols(.default = "c"))
  if (nrow(ov)) {
    map <- map |> left_join(rename(ov, lga_override = lga), by = "folder") |>
      mutate(method = if_else(!is.na(lga_override), "override", method),
             lga = coalesce(lga_override, lga)) |> select(-lga_override)
  }
  # LGAs with no folder at all
  missing <- master |> filter(!lga %in% map$lga) |>
    transmute(folder = NA_character_, lga, method = "NO_FOLDER", candidates = NA_character_)
  out <- bind_rows(map, missing) |> arrange(method %in% c("exact", "override"), method, folder)
  write_csv(out, file.path(out_dir, "md_folder_lga_map.csv"))
  message("Folder map: ", sum(map$method %in% c("exact", "override")), " clean, ",
          sum(!map$method %in% c("exact", "override")), " need review; ",
          nrow(missing), " LGAs have no folder. See ", file.path(out_dir, "md_folder_lga_map.csv"))
  map
}

# ---- 2. scan one file -------------------------------------------------------------------------
scan_file <- function(path) {
  raw <- readLines(path, warn = FALSE, encoding = "UTF-8")
  n_lines <- length(raw)
  line_no <- seq_len(n_lines)
  is_img  <- startsWith(raw, "![Image](data:") | nchar(raw, type = "bytes") > md_max_line_chars
  keep    <- !is_img
  txt     <- raw[keep]; ln <- line_no[keep]
  rm(raw)
  txt <- iconv(txt, from = "UTF-8", to = "UTF-8", sub = " ")

  # doc title: first heading, else first non-empty line
  is_head <- startsWith(txt, "#")
  nonempty <- which(str_trim(txt) != "")
  first_head <- which(is_head)[1]
  doc_title <- if (!is.na(first_head)) txt[first_head] else if (length(nonempty)) txt[nonempty[1]] else ""
  doc_title <- str_squish(str_remove(doc_title, "^#+\\s*")) |> str_sub(1, 140)

  hit_idx <- which(str_detect(txt, all_fogo_regex))
  n_hits_all <- length(hit_idx)
  truncated <- n_hits_all > md_max_hits_per_file
  if (truncated) hit_idx <- hit_idx[seq_len(md_max_hits_per_file)]

  hits <- tibble()
  if (length(hit_idx)) {
    head_pos <- which(is_head)
    head_txt <- str_squish(str_remove(txt[head_pos], "^#+\\s*"))
    hp <- findInterval(hit_idx, head_pos)
    heading <- ifelse(hp > 0, head_txt[pmax(hp, 1)], NA_character_)
    heading <- str_sub(heading, 1, 140)

    line <- txt[hit_idx]
    terms <- vapply(line, function(l) {
      paste(names(pattern_regexes)[vapply(pattern_regexes, function(r) str_detect(l, r), logical(1))], collapse = ";")
    }, character(1), USE.NAMES = FALSE)

    loc <- str_locate(line, all_fogo_regex)
    s <- pmax(1, loc[, 1] - md_snippet_chars %/% 2)
    e <- loc[, 2] + md_snippet_chars %/% 2
    snippet <- str_squish(str_sub(line, s, e))

    # date flags on a +/- context-lines window (non-invasive; never filters)
    ctx <- vapply(hit_idx, function(i) {
      w <- txt[max(1, i - md_context_lines):min(length(txt), i + md_context_lines)]
      paste(str_sub(w, 1, 600), collapse = " ")
    }, character(1), USE.NAMES = FALSE)
    years <- vapply(str_extract_all(ctx, re_year), function(y) paste(sort(unique(y)), collapse = ";"), character(1))
    has_my <- str_detect(ctx, re_monthyr)
    has_fy <- str_detect(ctx, re_fy)
    cues   <- vapply(str_extract_all(ctx, re_cues), function(y) paste(sort(unique(str_to_lower(y))), collapse = ";"), character(1))

    hits <- tibble(
      doc_title = doc_title, heading = heading, line_no = ln[hit_idx],
      terms = terms, n_terms = str_count(terms, ";") + (terms != ""),
      date_flag = years != "" | has_my | has_fy,
      years = years, month_year = has_my, fin_year = has_fy, date_cues = cues,
      snippet = snippet
    )
  }
  list(
    hits = hits,
    inv = tibble(n_lines = n_lines, n_skipped_data_lines = sum(is_img),
                 n_hits = n_hits_all, truncated = truncated, doc_title = doc_title)
  )
}

scan_folder <- function(folder) {
  cache_h <- file.path(cache_dir, paste0(safe_name(folder), "__hits.csv"))
  cache_i <- file.path(cache_dir, paste0(safe_name(folder), "__inv.csv"))
  if (!force && file.exists(cache_h) && file.exists(cache_i)) return(invisible("cached"))
  files <- list.files(file.path(md_dir, folder), pattern = "\\.(md|markdown)$", recursive = TRUE,
                      full.names = FALSE, ignore.case = TRUE)
  hits <- list(); inv <- list()
  for (f in files) {
    p <- file.path(md_dir, folder, f)
    res <- tryCatch(scan_file(p), error = function(e) {
      message("  ERROR in ", p, ": ", conditionMessage(e)); NULL })
    size_mb <- round(file.size(p) / 1e6, 2)
    if (is.null(res)) {
      inv[[f]] <- tibble(folder = folder, file = f, size_mb = size_mb, n_lines = NA, n_skipped_data_lines = NA,
                         n_hits = NA, truncated = NA, doc_title = "SCAN ERROR")
      next
    }
    inv[[f]] <- bind_cols(tibble(folder = folder, file = f, size_mb = size_mb), res$inv)
    if (nrow(res$hits)) hits[[f]] <- bind_cols(tibble(folder = folder, file = f), res$hits)
  }
  inv_df  <- bind_rows(inv)
  hits_df <- if (length(hits)) bind_rows(hits) else tibble()
  write_csv(hits_df, cache_h)
  write_csv(inv_df,  cache_i)
  invisible(paste0(nrow(inv_df), " files, ", nrow(hits_df), " hits"))
}

# ---- 3. run ------------------------------------------------------------------------------------
map <- build_map()
if (map_only) { message("--map-only: done."); quit(save = "no") }

folders <- map$folder[!is.na(map$folder)]
if (!is.null(only_folders)) folders <- intersect(folders, only_folders)
t0 <- Sys.time()
for (k in seq_along(folders)) {
  fo <- folders[k]
  r <- scan_folder(fo)
  message(sprintf("[%d/%d] %s: %s  (%.0f min elapsed)", k, length(folders), fo, r,
                  as.numeric(difftime(Sys.time(), t0, units = "mins"))))
}

# ---- 4. assemble -------------------------------------------------------------------------------
read_cached <- function(suffix) {
  fs <- list.files(cache_dir, pattern = paste0("__", suffix, "\\.csv$"), full.names = TRUE)
  fs <- fs[file.size(fs) > 5]
  if (!length(fs)) return(tibble())
  bind_rows(lapply(fs, read_csv, show_col_types = FALSE, col_types = cols(.default = "c")))
}
inv  <- read_cached("inv")
hits <- read_cached("hits")
lookup <- map |> filter(!is.na(folder)) |> select(folder, lga, match_status = method)

if (nrow(inv)) {
  inv <- inv |> left_join(lookup, by = "folder") |> relocate(lga, match_status)
  write_csv(inv, file.path(out_dir, "md_inventory.csv"))
}
if (nrow(hits)) {
  hits <- hits |>
    left_join(lookup, by = "folder") |>
    mutate(line_no = as.integer(line_no), n_terms = as.integer(n_terms)) |>
    select(lga, match_status, folder, file, doc_title, heading, line_no, terms, n_terms,
           date_flag, years, month_year, fin_year, date_cues, snippet) |>
    arrange(lga, folder, file, line_no)
  write_csv(hits, file.path(out_dir, "md_hits.csv"))
  message("md_hits.csv: ", nrow(hits), " hits across ", n_distinct(hits$folder), " folders (",
          sum(hits$date_flag %in% c(TRUE, "TRUE")), " with a date flag).")
} else message("No hits found.")
message("Done. Review ", file.path(out_dir, "md_folder_lga_map.csv"),
        " first; fix mismatches in md_lga_overrides.csv and re-run (no rescan needed).")

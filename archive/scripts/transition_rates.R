# =============================================================================
# Census migration tables: 1-year and 5-year (CLEA2026.04)
# =============================================================================
#
# WHAT THIS DOES
#   Loads the two ABS TableBuilder exports in data/raw/:
#     lga21x25_migration_1yr.csv   LGA of usual residence 1 year ago  x  LGA now
#     lga21x25_migration_5yr.csv   LGA of usual residence 5 years ago x  LGA now
#   (2021 Census, persons) and tidies the labels, giving two data frames:
#     migration_1yr, migration_5yr
#
# THE TABLES
#   Rows    = where people lived 1 (or 5) years before the 2021 Census. TableBuilder
#             labels these with 2021 LGA names, e.g. "Armidale Regional", "Moreland".
#   Columns = where people lived on Census night, labelled with 2025 LGA names,
#             e.g. "Armidale", "Merri-bek".
#   Cell    = number of people. The ABS randomly adjusts cells for confidentiality,
#             so small cells are unreliable and cells don't add up exactly to totals.
#
# WHAT THE CLEANUP DOES
#   - Adds each origin row's 2025 LGA name (from_lga), via LGA codes in the
#     LGA_Correspondence sheet, so rows and columns use the same names.
#   - Flags every row and column by type, because the tables also hold non-LGA
#     categories (see classify_area). Rows get a from_type column; columns are
#     described in the destination_types data frame.
#   - Drops the ABS "Total" row and column; recompute with rowSums/colSums if needed.
#   - Filters to the regions population_growth.R uses (see filter_to_model): the
#     model's LGAs, plus Overseas as an origin.
#
# OUTPUT (wide: one row per origin, one column per destination)
#   migration_1yr / migration_5yr          filtered: 548 LGA destinations; 547 LGA
#                                          origins + Overseas (Groote Archipelago
#                                          has no 2021 origin row)
#   migration_1yr_all / migration_5yr_all  every published row and column
#   Columns of each:
#     from_lga_2021  origin label as published (2021 LGA name or category)
#     from_lga       origin as a 2025 LGA name (same as from_lga_2021 for non-LGAs)
#     from_type      lga, overseas, undefined, no_usual_address, migratory,
#                    not_stated or not_applicable
#     <destination>  one numeric column per destination, named as published
#   destination_types
#     to_lga, to_type  type of each destination column (lga, no_usual_address, migratory)
#
#   LGA-to-LGA flows only (drops the Overseas row):
#     migration_1yr[migration_1yr$from_type == "lga", ]
#
# HOW TO USE
#   Working directory = this project folder. Needs readxl (to read the
#   correspondence and regional population sheets). Functions are defined first;
#   the commands that load, tidy and filter the data are at the bottom. Run them
#   line by line, or source the file; the data frames land in your environment.
# =============================================================================


# ---- Settings ---------------------------------------------------------------

paths <- list(
  migration_1yr  = "data/raw/lga21x25_migration_1yr.csv",
  migration_5yr  = "data/raw/lga21x25_migration_5yr.csv",
  correspondence = "data/raw/LGA_Correspondence.xlsx",
  regional_pop   = "data/raw/LGA_RegionalPopulation_2025_1.xlsx"  # the model's LGA list
)

# Filtering, matching population_growth.R: keep only the model's LGAs (the 2025 LGAs
# in the regional population sheet) as origins and destinations, plus these extra
# origin rows. Overseas stays as an origin because it says where overseas arrivals
# settle; there is no Overseas column (the Census can't count emigrants).
added_origins <- "Overseas"


# ---- Reading ----------------------------------------------------------------

# Reads a TableBuilder CSV as a character matrix. The file has title and footnote
# lines around the table, so rows have different numbers of fields; `fill` pads
# them out to the widest row. Blank lines are skipped.
read_tablebuilder <- function(path) {
  width <- max(count.fields(path, sep = ",", quote = "\"", blank.lines.skip = TRUE), na.rm = TRUE)
  m <- read.csv(path, header = FALSE, colClasses = "character", fill = TRUE,
                col.names = paste0("V", seq_len(width)), blank.lines.skip = TRUE,
                encoding = "UTF-8")
  m <- as.matrix(m)
  m[m == ""] <- NA
  dimnames(m) <- NULL
  m
}

# Reads the correspondence workbook as a character matrix with no header, so the
# parser can find its header row by label
read_correspondence_sheet <- function(path) {
  as.matrix(readxl::read_excel(path, col_names = FALSE, col_types = "text", .name_repair = "minimal"))
}


# ---- Parsing ----------------------------------------------------------------

# 2021 LGA name -> 2025 LGA name, matched on LGA code. A short table to the right
# of the main one lists codes that changed between 2021 and 2025 (e.g. East
# Arnhem); those are applied before matching. Same logic as population_growth.R.
parse_correspondence <- function(m) {
  hdr <- which(apply(m, 1, function(r) any(r %in% "LGA_CODE_2021")))[1]
  h <- m[hdr, ]
  cols <- function(label) which(h %in% label)
  rows <- (hdr + 1):nrow(m)
  code21 <- m[rows, cols("LGA_CODE_2021")[1]]
  name21 <- m[rows, cols("LGA_NAME_2021")]
  code25 <- m[rows, cols("LGA_CODE_2025")[1]]
  name25 <- m[rows, cols("LGA_NAME_2025")]
  chg_from <- m[rows, cols("LGA_CODE_2021")[2]]
  chg_to   <- m[rows, cols("LGA_CODE_2025")[2]]
  keep <- !is.na(chg_from)
  recoded <- ifelse(code21 %in% chg_from[keep], chg_to[keep][match(code21, chg_from[keep])], code21)
  ok <- !is.na(name21)
  data.frame(name21 = trimws(name21[ok]), name25 = name25[match(recoded, code25)][ok])
}

# Type of each row or column label. Anything that isn't one of these categories
# is an LGA.
#   overseas          lived overseas 1/5 years ago (rows only)
#   undefined         "State Undefined (..)" / "Capital City Undefined (..)": in that
#                     state or capital city, LGA not known (rows only)
#   no_usual_address  no usual address (homeless, travelling, etc.), by state
#   migratory         "Migratory - Offshore - Shipping", by state
#   not_stated        didn't answer the question (rows only)
#   not_applicable    under 1 (or under 5) years old, so had no address then (rows only)
classify_area <- function(x) {
  type <- rep("lga", length(x))
  type[x == "Overseas"] <- "overseas"
  type[grepl("^(State|Capital City) Undefined", x)] <- "undefined"
  type[grepl("^No usual address", x)] <- "no_usual_address"
  type[grepl("^Migratory", x)] <- "migratory"
  type[x == "Not stated"] <- "not_stated"
  type[x == "Not applicable"] <- "not_applicable"
  type
}

# Turns one TableBuilder matrix into the wide data frame described at the top.
# `origin_label` is the row-header text, "LGA (1YR)" or "LGA (5YR)".
tidy_migration <- function(m, corr, origin_label) {
  hdr <- which(trimws(m[, 1]) == "LGA (UR)")[1]          # row of destination names
  first <- which(trimws(m[, 1]) == origin_label)[1] + 1  # first data row
  tot_row <- which(trimws(m[, 1]) == "Total")[1]         # ABS column totals (dropped)
  if (anyNA(c(hdr, first, tot_row))) stop("Unexpected layout: no '", origin_label, "' table")

  dest_cols <- which(!is.na(m[hdr, ]))[-1]
  dest_cols <- dest_cols[m[hdr, dest_cols] != "Total"]   # drop ABS row totals
  rows <- first:(tot_row - 1)
  destinations <- trimws(m[hdr, dest_cols])
  origins21 <- trimws(m[rows, 1])

  counts <- matrix(as.numeric(m[rows, dest_cols]), nrow = length(rows),
                   dimnames = list(NULL, destinations))
  if (anyNA(counts)) stop("Non-numeric cells in the ", origin_label, " table")

  # Origin names in 2025 terms. Non-LGA rows keep their label.
  from_type <- classify_area(origins21)
  from_lga <- corr$name25[match(origins21, corr$name21)]
  unmatched <- origins21[from_type == "lga" & is.na(from_lga)]
  if (length(unmatched)) stop("No 2025 name for 2021 LGA(s): ", paste(unmatched, collapse = ", "))
  from_lga[from_type != "lga"] <- origins21[from_type != "lga"]

  out <- data.frame(from_lga_2021 = origins21, from_lga = from_lga, from_type = from_type,
                    stringsAsFactors = FALSE)
  cbind(out, as.data.frame(counts, check.names = FALSE))
}

# The model's LGAs: the 2025 LGA names in the regional population sheet
read_model_lgas <- function(path) {
  m <- as.matrix(readxl::read_excel(path, col_names = FALSE, col_types = "text", .name_repair = "minimal"))
  col <- which(m[1, ] == "Local Government Areas 2025 name")
  lgas <- m[-1, col]
  lgas[!is.na(lgas)]
}

# Removes the regions population_growth.R leaves out of its transition matrix:
#   rows:    anything that isn't a model LGA or an added origin (Overseas), i.e.
#            State/Capital City Undefined, No usual address, Migratory, Not stated
#            and Not applicable
#   columns: anything that isn't a model LGA, i.e. No usual address and Migratory
# Rows and columns stay in the order they were published.
filter_to_model <- function(d, model_lgas, added_origins) {
  missing <- setdiff(model_lgas, names(d))
  if (length(missing)) stop("Model LGAs with no destination column: ", paste(missing, collapse = ", "))
  keep_rows <- d$from_lga %in% c(model_lgas, added_origins)
  keep_cols <- c("from_lga_2021", "from_lga", "from_type", intersect(names(d), model_lgas))
  out <- d[keep_rows, keep_cols]
  rownames(out) <- NULL
  out
}


# ---- Load and tidy ----------------------------------------------------------

# Lookups: 2021 -> 2025 LGA names, and the model's LGA list
corr <- parse_correspondence(read_correspondence_sheet(paths$correspondence))
model_lgas <- read_model_lgas(paths$regional_pop)

# Full tables, every published row and column
migration_1yr_all <- tidy_migration(read_tablebuilder(paths$migration_1yr), corr, "LGA (1YR)")
migration_5yr_all <- tidy_migration(read_tablebuilder(paths$migration_5yr), corr, "LGA (5YR)")

# Type of each destination column. Both tables have the same columns, so one
# lookup serves both.
dest <- names(migration_1yr_all)[-(1:3)]
stopifnot(identical(dest, names(migration_5yr_all)[-(1:3)]))
destination_types <- data.frame(to_lga = dest, to_type = classify_area(dest), stringsAsFactors = FALSE)

# ---- Filter to the model's regions ------------------------------------------

migration_1yr <- filter_to_model(migration_1yr_all, model_lgas, added_origins)
migration_5yr <- filter_to_model(migration_5yr_all, model_lgas, added_origins)

# What the filter removed, by type
table(migration_1yr_all$from_type[!migration_1yr_all$from_lga %in% migration_1yr$from_lga])  # rows
table(classify_area(setdiff(dest, names(migration_1yr))))                                     # columns

# Persons kept vs published (all cells)
c(kept = sum(migration_1yr[-(1:3)]), all = sum(migration_1yr_all[-(1:3)]))
c(kept = sum(migration_5yr[-(1:3)]), all = sum(migration_5yr_all[-(1:3)]))

# -----------------------------------------------------------------------------

# LGAs that appear as both an origin (row) and a destination (column)
lgas <- migration_1yr$from_lga[migration_1yr$from_type == "lga"]

matrix.1 <- as.matrix(migration_1yr[match(lgas, migration_1yr$from_lga), lgas])
rownames(matrix.1) <- lgas

matrix.5 <- as.matrix(migration_5yr[match(lgas, migration_5yr$from_lga), lgas])
rownames(matrix.5) <- lgas


# Row-wise %: share of each origin LGA's people living in each destination LGA
pct.1 <- matrix.1 / rowSums(matrix.1)
pct.5 <- matrix.5 / rowSums(matrix.5)

pct.5_5root <- pct.5 ^ 0.2

rp <- as.data.frame(readxl::read_excel("data/raw/LGA_RegionalPopulation_2025_1.xlsx", .name_repair = "minimal"))

backtest <- function(A, rp) {
  rp <- rp[match(rownames(A), rp[["Local Government Areas 2025 name"]]), ]
  do.call(rbind, lapply(c("2021-22", "2022-23", "2023-24", "2024-25"), function(y) {
    erp <- rp[[paste("Estimated resident population", substr(y, 1, 4))]]   # start of year
    pred_dep <- erp * (1 - diag(A))
    pred_arr <- drop(crossprod(A, erp)) - erp * diag(A)
    act_arr <- rp[[paste("Internal arrivals", y)]]
    act_dep <- rp[[paste("Internal departures", y)]]
    data.frame(year = y, lga = rownames(A), erp,
               act_dep, pred_dep, act_net = act_arr - act_dep, pred_net = pred_arr - pred_dep)
  }))
}

score <- function(d) c(
  move_rate_actual = sum(d$act_dep) / sum(d$erp),
  move_rate_pred   = sum(d$pred_dep) / sum(d$erp),
  mae_dep_per_1000 = 1000 * sum(abs(d$pred_dep - d$act_dep)) / sum(d$erp),
  mae_net_per_1000 = 1000 * sum(abs(d$pred_net - d$act_net)) / sum(d$erp),
  cor_net_weighted = cov.wt(cbind(d$pred_net / d$erp, d$act_net / d$erp), wt = d$erp, cor = TRUE)$cor[1, 2]
)

bt1 <- backtest(pct.1 / 100, rp)
bt5 <- backtest(pct.5_5root, rp)
rbind(one_year = score(bt1), five_year_root = score(bt5))
sapply(split(bt5, bt5$year), score)   # year by year

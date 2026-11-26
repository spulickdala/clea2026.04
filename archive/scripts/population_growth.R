# =============================================================================
# Municipal population growth benchmarks (CLEA2026.04)
# =============================================================================
#
# WHAT THIS DOES
#   Projects the population of every Local Government Area (LGA) in Australia one
#   year at a time, then maps the growth at the resolution you choose. It is an R
#   port of "20261027 CLEA2026.04 - Muni Growth Benchmarks.xlsx" and reads only the
#   raw sheets copied into raw_data/.
#
# HOW THE MODEL WORKS (workbook sheet in brackets)
#   1. Transition matrix [1.1]. From the 2021 Census we know where people lived one
#      year ago and where they live now, by LGA. That table is fitted (IPF, see
#      build_transition_matrix) into "shares": of everyone in LGA A, what fraction
#      lives in LGA B a year later. An extra "Overseas" row says where overseas
#      arrivals settle.
#   2. Natural increase rates [1.2]. Births minus deaths as a share of population,
#      per LGA. Taken as the average of the last X years (config$nat_inc_avg_years).
#   3. Projection [1.3]. For each year:
#        natural ERP = start population + people moving in - people moving out
#                      + net overseas migration + births
#      Net overseas migration (NOM) is the Budget 2026-27 national figure, split
#      across Greater Capital City Statistical Areas (GCCSAs) by their NOM in the
#      PROJECTIONS sheet, then across each GCCSA's LGAs by Census overseas-arrival
#      shares. Then every LGA in a GCCSA is scaled by the same factor so the GCCSA
#      total grows at the rate in the PROJECTIONS sheet.
#   4. Growth [1.4, 1.5]. Year-on-year and cumulative growth, summed up to State,
#      GCCSA, SA4, Cleanaway region or kept at LGA level.
#
# HOW TO RUN
#   Working directory = this project folder.
#   install.packages(c("readxl", "sf", "ggplot2"))   # once
#   1. Edit the settings in `config` below (years to project, natural increase
#      averaging, what to plot).
#   2. Run the whole script (RStudio "Source", or `Rscript population_growth.R`).
#   Maps (PNG) and the numbers behind them (CSV) are saved to outputs/.
#   Packages: readxl (reading raw_data), sf + ggplot2 (maps). The model is base R.
#
# DIFFERENCES FROM THE WORKBOOK (all intentional)
#   - ERP and natural increase come from one sheet, LGA_RegionalPopulation_2025_1,
#     and natural increase can be averaged over several years (the workbook used
#     2024-25 only). Unincorp. Other Territories gets its actual natural increase
#     rather than the workbook's 0.
#   - LGAs are matched to SA4, Cleanaway region and map shapes by LGA code, not name,
#     so names spelled differently in the shapefile (e.g. "Bayside (Vic.)" vs
#     "Bayside (Vic)") need no manual renaming.
#   - Calibration is to GCCSA projections (PROJECTIONS sheet), not the national
#     Budget total. Growth RATES are matched, not levels, because the PROJECTIONS
#     starting populations differ from ABS ERP. Other Territories has no GCCSA
#     projection, so it is left uncalibrated and gets no overseas migration.
#   - NOM is an input (Budget total, apportioned via PROJECTIONS and the Census),
#     not the balancing figure the workbook derived from the national target.
#     migration_in now counts moves between LGAs only; NOM has its own column.
#   - LGA -> GCCSA uses each LGA's largest-overlap SA4, plus the manual overrides in
#     config$gccsa_overrides for LGAs that route puts in the wrong GCCSA.
# =============================================================================


# ---- Settings ---------------------------------------------------------------

config <- list(
  # ---- Input files ----
  raw_dir = "data/raw",  # one .xlsx per raw sheet, copied from the workbook
  lga_shp = "data/shapefiles/LGA_2026_AUST_SHP_GDA2020/LGA_2026_AUST_GDA2020.shp",  # LGA boundaries + codes
  sa4_shp = "data/shapefiles/SA4_2026_AUST_SHP_GDA2020/SA4_2026_AUST_GDA2020.shp",  # SA4 -> GCCSA lookup

  # ---- Projection ----
  # Years to project from the June 2025 base. 5 = 2025-26 to 2029-30.
  # Maximum 11 (to 2035-36, the last consecutive year in the PROJECTIONS sheet).
  n_years = 5,

  # Natural increase rate = average of the annual rates over the last X years in the
  # regional population sheet (available: 2021-22 to 2024-25, so X = 1 to 4).
  # X = 1 uses 2024-25 only, as the workbook did. Larger X smooths out one-off years,
  # which matters most for small LGAs where a handful of births or deaths swings the rate.
  nat_inc_avg_years = 4,

  # ---- Transition matrix (IPF) ----
  ipf_max_iter  = 300,     # iterations; 1 iteration = fit rows, then fit columns
  ipf_tolerance = 0.0005,  # "converged" if every column total is within 0.05% of target
  # New 2025 LGAs that have no row in the 2021 Census migration table borrow the
  # migration pattern of the LGA they were split from
  new_lga_parents = c("Groote Archipelago" = "East Arnhem"),
  # Non-LGA origins added as matrix rows. "Overseas" = where overseas arrivals settle.
  # They have no column: the Census only counts people living in Australia, so it
  # cannot show emigration.
  added_origins = "Overseas",

  # ---- GCCSA calibration ----
  # PROJECTIONS block titles -> ABS GCCSA names (as spelled in the SA4 shapefile)
  gccsa_names = c(
    "SYDNEY" = "Greater Sydney",       "REST OF NSW" = "Rest of NSW",
    "MELBOURNE" = "Greater Melbourne", "REST OF VICTORIA" = "Rest of Vic",
    "BRISBANE" = "Greater Brisbane",   "REST OF QUEENSLAND" = "Rest of Qld",
    "ADELAIDE" = "Greater Adelaide",   "REST OF SOUTH AUSTRALIA" = "Rest of SA",
    "PERTH" = "Greater Perth",         "REST OF WESTERN AUSTRALIA" = "Rest of WA",
    "HOBART" = "Greater Hobart",       "REST OF TASMANIA" = "Rest of Tas",
    "DARWIN" = "Greater Darwin",       "REST OF NORTHERN TERRITORY" = "Rest of NT",
    "AUSTRALIAN CAPITAL TERRITORY" = "Australian Capital Territory"
  ),
  # The workbook's lga_to_sa4 sheet renamed some SA4s to match the Cleanaway Regions
  # sheet. These map them back to the official 2026 SA4 names for the GCCSA lookup.
  sa4_name_fixes = c(
    "NSW - Central West" = "Central West",
    "Victoria - North West" = "North West",
    "Tasmania - South East" = "South East",
    "Tasmania - West and North West" = "West and North West",
    "Western Australia - Outback" = "Western Australia - Outback (North)"  # both halves are Rest of WA
  ),
  # LGAs whose largest-area SA4 is in a different GCCSA from where most of their
  # people live. Add a line here to move an LGA.
  gccsa_overrides = c(
    "Kingborough"    = "Greater Hobart",  # Kingston, Blackmans Bay
    "Derwent Valley" = "Greater Hobart"   # New Norfolk
  ),

  # ---- What to plot (edit these, then run the script) ----
  # Resolution(s): any of "State", "GCCSA", "Cleanaway region", "SA4", "LGA"
  plot_levels   = c("SA4"),
  # Years: "all" or specific years, e.g. c("2026-27", "2029-30")
  plot_years    = "all",
  # "annual" = growth over the previous year, "cumulative" = growth since 2024-25
  plot_measures = c("annual"),
  # NULL for all of Australia, or state name(s) to zoom to, e.g. c("Victoria", "Tasmania")
  plot_states   = NULL,

  # ---- Where outputs go ----
  output_dir = "archive/outputs",  # PNG maps + one CSV of population and growth per resolution
  plot_width = 10, plot_height = 8, plot_dpi = 300  # inches, inches, dots per inch
)

# Resolutions you can plot or tabulate
LEVELS <- c("State", "GCCSA", "Cleanaway region", "SA4", "LGA")


# ---- Loading ----------------------------------------------------------------

# Reads one raw_data workbook as a plain character matrix: no header row, every
# cell as text. The parsers below then find rows and columns by their labels
# (e.g. the row that says "Total"), so they don't break if a sheet shifts by a row.
read_sheet <- function(name, dir = config$raw_dir) {
  path <- file.path(dir, paste0(name, ".xlsx"))
  d <- readxl::read_excel(path, col_names = FALSE, col_types = "text", .name_repair = "minimal")
  as.matrix(d)
}

# Everything the model needs, unparsed. The two .dbf files are the attribute tables
# of the shapefiles (codes and names only, no shapes), read without the sf package.
read_raw <- function() {
  list(
    regional_pop   = read_sheet("LGA_RegionalPopulation_2025_1"),  # ERP, births, deaths by LGA
    migration      = read_sheet("lga21x25_migration"),             # Census 1-year-ago x now
    correspondence = read_sheet("LGA_Correspondence"),             # 2021 -> 2025 LGA names
    projections    = read_sheet("PROJECTIONS"),                    # GCCSA population projections
    budget         = read_sheet("BUDGET 2026-27"),                 # national NOM
    lga_to_sa4     = read_sheet("lga_to_sa4"),                     # LGA -> largest-overlap SA4
    cleanaway      = read_sheet("Cleanaway Regions"),              # SA4 -> Cleanaway region
    shp_attributes = foreign::read.dbf(sub("\\.shp$", ".dbf", config$lga_shp), as.is = TRUE),
    sa4_attributes = foreign::read.dbf(sub("\\.shp$", ".dbf", config$sa4_shp), as.is = TRUE)
  )
}

# Small helpers
num <- function(x) as.numeric(x)
# First row whose cell in column `col` equals `label`
find_row <- function(m, label, col = 1) which(trimws(m[, col]) == label)[1]
# Treat the first row of a character matrix as column names
with_header <- function(m) {
  d <- as.data.frame(m[-1, , drop = FALSE], stringsAsFactors = FALSE)
  names(d) <- m[1, ]
  d
}


# ---- Parsing ----------------------------------------------------------------

# 2021 LGA name -> 2025 LGA name.
# The Census migration table uses 2021 LGA names; the model uses 2025 names. Each
# 2021 LGA is matched to 2025 by its code, after applying the short table of codes
# that changed between 2021 and 2025 (e.g. East Arnhem was recoded).
# Replaces the formula column G of the LGA_Correspondence sheet.
parse_correspondence <- function(m) {
  hdr <- which(apply(m, 1, function(r) any(r %in% "LGA_CODE_2021")))[1]
  h <- m[hdr, ]
  cols <- function(label) which(h %in% label)
  rows <- (hdr + 1):nrow(m)
  # Main table (first occurrence of each header)
  code21 <- m[rows, cols("LGA_CODE_2021")[1]]
  name21 <- m[rows, cols("LGA_NAME_2021")]
  code25 <- m[rows, cols("LGA_CODE_2025")[1]]
  name25 <- m[rows, cols("LGA_NAME_2025")]
  # Code-change table to the right (second occurrence of the code headers)
  chg_from <- m[rows, cols("LGA_CODE_2021")[2]]
  chg_to   <- m[rows, cols("LGA_CODE_2025")[2]]
  keep <- !is.na(chg_from)
  recoded <- ifelse(code21 %in% chg_from[keep], chg_to[keep][match(code21, chg_from[keep])], code21)
  matched <- name25[match(recoded, code25)]
  ok <- !is.na(name21)
  data.frame(name21 = trimws(name21[ok]), name25 = ifelse(is.na(matched[ok]), "No match", matched[ok]))
}

# ABS TableBuilder table: LGA one year ago (rows) x LGA of usual residence now (columns).
# Returns the counts matrix plus the ABS row and column totals. The totals include
# people in rows/columns the model doesn't use (no usual address, migratory, etc.),
# which build_transition_matrix nets out.
parse_migration <- function(m, corr) {
  hdr <- find_row(m, "LGA (UR)")              # row of destination (column) names
  first <- which(trimws(m[, 1]) %in% c("LGA (1YR)", "LGA (5YR)"))[1] + 1  # first data row (1- or 5-year table)
  tot_row <- find_row(m, "Total")             # ABS column totals
  data_cols <- which(!is.na(m[hdr, ]))[-1]
  tot_col <- data_cols[m[hdr, data_cols] == "Total"]  # ABS row totals
  data_cols <- data_cols[data_cols < tot_col]
  rows <- first:(tot_row - 1)
  data <- matrix(num(m[rows, data_cols]), nrow = length(rows))
  data[is.na(data)] <- 0
  names21 <- trimws(m[rows, 1])
  # Origins are labelled with 2021 names; add their 2025 names (replaces the sheet's column B)
  names25 <- corr$name25[match(names21, corr$name21)]
  names25[is.na(names25)] <- "No match"
  list(
    data = data,
    col_names = m[hdr, data_cols],
    row_names21 = names21,
    row_names25 = names25,
    row_total = num(m[rows, tot_col]),
    col_total = num(m[tot_row, data_cols])
  )
}

# One line of the PROJECTIONS sheet for every GCCSA: one row per GCCSA, one column
# per financial year. `row` is the line's label, e.g. "Population at end of year" or
# "Net Overseas Migration (NOM)".
# Each block in the sheet is a title (e.g. "SYDNEY"), a header row of years, then
# components of change, then "Population at end of year". Only consecutive years are
# kept, because the sheet jumps from 2035-36 to 2065-66.
parse_projections <- function(m, row = "Population at end of year", gccsa_names = config$gccsa_names) {
  hdrs <- which(trimws(m[, 1]) == "POPULATION PROJECTIONS (number of people)")
  ends <- which(trimws(m[, 1]) == row)
  # Block title = last non-empty cell in column 1 above the header row
  titles <- vapply(hdrs, function(h) tail(na.omit(m[seq_len(h - 1), 1]), 1), "")
  cols <- which(!is.na(m[hdrs[1], ]))[-1]
  years <- m[hdrs[1], cols]
  start_year <- as.integer(substr(years, 1, 4))
  keep <- cumsum(c(0, diff(start_year) != 1)) == 0  # stop at the first gap in years
  # For each block, the first matching row below its header
  out <- t(vapply(hdrs, function(h) num(m[ends[ends > h][1], cols[keep]]), numeric(sum(keep))))
  if (length(hdrs) == 1) out <- matrix(out, nrow = 1)
  unknown <- setdiff(titles, names(gccsa_names))
  if (length(unknown)) stop("No GCCSA name for PROJECTIONS block(s): ", paste(unknown, collapse = ", "))
  dimnames(out) <- list(unname(gccsa_names[titles]), years[keep])
  out
}

# National net overseas migration (NOM) from the Budget 2026-27 sheet, named by
# financial year (e.g. "2025-26" = NOM during July 2025 to June 2026).
parse_budget_nom <- function(m) {
  hdr <- find_row(m, "POPULATION PROJECTIONS (number of people)")
  nom <- find_row(m, "Net Overseas Migration (NOM)")
  cols <- which(!is.na(m[hdr, ]))[-1]
  setNames(num(m[nom, cols]), m[hdr, cols])
}

# Annual natural increase rate for every year in the regional population sheet:
#   rate(year) = natural increase in that year / ERP at the start of that year
# e.g. 2023-24 rate = "Natural increase 2023-24" / "Estimated resident population 2023"
# (ERP is at 30 June, so ERP 2023 is the population at the start of 2023-24.)
# Returns a matrix: one row per LGA, one column per year, oldest year first.
natural_increase_rates <- function(rp) {
  ni_cols <- grep("^Natural increase \\d{4}-\\d{2}$", names(rp), value = TRUE)
  years <- sub("Natural increase ", "", ni_cols)
  start_erp_cols <- paste("Estimated resident population", substr(years, 1, 4))
  missing <- setdiff(start_erp_cols, names(rp))
  if (length(missing)) stop("Regional population sheet lacks: ", paste(missing, collapse = ", "))
  rates <- sapply(seq_along(ni_cols), function(i) num(rp[[ni_cols[i]]]) / num(rp[[start_erp_cols[i]]]))
  rates <- matrix(rates, ncol = length(years), dimnames = list(NULL, years))
  rates[, order(years), drop = FALSE]
}

# Builds the LGA table the model runs on, plus the parsed migration data and
# GCCSA projections. One row per 2025 LGA, in the regional population sheet's order.
prepare_inputs <- function(raw, nat_inc_avg_years = config$nat_inc_avg_years) {
  rp <- with_header(raw$regional_pop)
  rp <- rp[!is.na(rp[["Local Government Areas 2025 code"]]), ]
  lgas <- data.frame(
    code     = rp[["Local Government Areas 2025 code"]],
    lga      = rp[["Local Government Areas 2025 name"]],
    state    = rp[["State name 2021"]],
    erp_2025 = num(rp[["Estimated resident population 2025"]]),  # the model's starting population
    stringsAsFactors = FALSE
  )

  # Natural increase: average of the annual rates over the last X years.
  # A year with no data for an LGA is skipped; an LGA with no data at all gets 0.
  rates <- natural_increase_rates(rp)
  if (nat_inc_avg_years < 1 || nat_inc_avg_years > ncol(rates))
    stop("nat_inc_avg_years must be between 1 and ", ncol(rates),
         " (years available: ", paste(colnames(rates), collapse = ", "), ")")
  used <- tail(colnames(rates), nat_inc_avg_years)
  avg <- rowMeans(rates[, used, drop = FALSE], na.rm = TRUE)
  lgas$nat_inc_rate <- ifelse(is.nan(avg), 0, avg)

  # Regions, all keyed off the LGA code:
  #   code -> shapefile LGA name -> SA4 (largest area overlap, lga_to_sa4 sheet)
  #        -> Cleanaway region (Solids_Region column of the Cleanaway Regions sheet)
  #        -> GCCSA (from the SA4 shapefile, then the manual overrides)
  shp <- raw$shp_attributes
  sa4 <- with_header(raw$lga_to_sa4)
  cw <- with_header(raw$cleanaway)
  lgas$shp_name <- shp$LGA_NAME26[match(lgas$code, shp$LGA_CODE26)]
  lgas$sa4 <- sa4[["SA4 name"]][match(lgas$shp_name, sa4[["LGA name"]])]
  lgas$cleanaway_region <- cw[["Solids_Region"]][match(lgas$sa4, cw[["Region"]])]
  sa4_key <- ifelse(lgas$sa4 %in% names(config$sa4_name_fixes), config$sa4_name_fixes[lgas$sa4], lgas$sa4)
  lgas$gccsa <- raw$sa4_attributes$GCC_NAME26[match(sa4_key, raw$sa4_attributes$SA4_NAME26)]
  override <- lgas$lga %in% names(config$gccsa_overrides)
  lgas$gccsa[override] <- config$gccsa_overrides[lgas$lga[override]]
  unmapped <- lgas$lga[is.na(lgas$sa4) | is.na(lgas$cleanaway_region) | is.na(lgas$gccsa)]
  if (length(unmapped)) warning("No SA4/GCCSA/Cleanaway region for: ", paste(unmapped, collapse = ", "))

  corr <- parse_correspondence(raw$correspondence)
  list(
    lgas = lgas,
    nat_inc_rates = data.frame(code = lgas$code, lga = lgas$lga, rates, check.names = FALSE),
    nat_inc_years_used = used,
    migration = parse_migration(raw$migration, corr),
    gccsa_projections = parse_projections(raw$projections),
    gccsa_nom = parse_projections(raw$projections, "Net Overseas Migration (NOM)"),
    national_nom = parse_budget_nom(raw$budget)
  )
}


# ---- Step 1: Transition matrix [sheet 1.1] ----------------------------------

# Turns the Census migration counts into "shares": row A, column B = the fraction of
# people living in LGA A one year ago who now live in LGA B. Each row sums to 1.
#
# Why IPF (iterative proportional fitting): the raw counts are randomly perturbed
# by the ABS for confidentiality, and leaving out non-LGA rows/columns (no usual
# address, migratory, etc.) unbalances them. IPF adjusts the counts so every row
# adds up to its ABS row total and every column to its ABS column total, while
# keeping the pattern of the original counts as closely as possible. It alternates:
# scale each row to hit its row total, then each column to hit its column total,
# and repeats until both hold.
build_transition_matrix <- function(mig, model_lgas,
                                    new_lga_parents = config$new_lga_parents,
                                    added_origins = config$added_origins,
                                    max_iter = config$ipf_max_iter,
                                    tolerance = config$ipf_tolerance) {
  missing <- setdiff(model_lgas, mig$col_names)
  if (length(missing)) stop("Model LGAs not in migration data: ", paste(missing, collapse = ", "))

  # Destinations (columns) = model LGAs. Origins (rows) = model LGAs that existed in
  # 2021, plus "Overseas". Origins are found by 2025 name first, then 2021 name
  # (needed for "Overseas", which isn't an LGA).
  regions <- model_lgas
  origins <- c(setdiff(regions, names(new_lga_parents)), added_origins)
  origin_row <- match(origins, mig$row_names25)
  origin_row[is.na(origin_row)] <- match(origins, mig$row_names21)[is.na(origin_row)]
  if (anyNA(origin_row)) stop("No migration row for: ", paste(origins[is.na(origin_row)], collapse = ", "))
  dest_col <- match(regions, mig$col_names)

  # Starting counts ("seed") and the totals to fit them to. Totals are reduced by
  # the counts in the rows/columns we dropped. Column totals are then rescaled to
  # add up to the same grand total as the rows, otherwise IPF cannot converge.
  seed <- mig$data[origin_row, dest_col, drop = FALSE]
  row_target <- mig$row_total[origin_row] - (rowSums(mig$data[origin_row, , drop = FALSE]) - rowSums(seed))
  col_target <- mig$col_total[dest_col] - colSums(mig$data[-origin_row, dest_col, drop = FALSE])
  col_target <- col_target * sum(row_target) / sum(col_target)

  # IPF. Rather than rescaling the whole matrix each pass, keep one factor per row
  # (a) and one per column (b): fitted count = a[row] * seed * b[column].
  safe_div <- function(x, y) ifelse(y > 0, x / y, 0)
  b <- rep(1, length(regions))
  for (i in seq_len(max_iter)) {
    a <- safe_div(row_target, drop(seed %*% b))        # fit rows
    b <- safe_div(col_target, drop(crossprod(seed, a)))  # fit columns
  }
  # Convergence check: after a final row fit, how far are the columns from target?
  a <- safe_div(row_target, drop(seed %*% b))
  fitted_cols <- b * drop(crossprod(seed, a))
  max_err <- max(ifelse(col_target > 0, abs(fitted_cols - col_target) / col_target, 0))

  # Shares: each fitted row divided by its row sum. The row factor `a` cancels out,
  # so only `b` is needed.
  labels <- c(regions, added_origins)
  den <- drop(seed %*% b)
  shares <- sweep(seed, 2, b, "*") / ifelse(den > 0, den, 1)
  shares <- cbind(shares, matrix(0, nrow(shares), length(added_origins)))  # nobody moves "to" Overseas
  stay <- outer(origins, labels, "==") * 1
  shares[den <= 0, ] <- stay[den <= 0, ]  # an origin with no data keeps 100% of its people
  dimnames(shares) <- list(origins, labels)

  # New 2025 LGAs have no 2021 row of their own, so they copy their parent LGA's row
  src <- ifelse(labels %in% names(new_lga_parents), new_lga_parents[labels], labels)
  tm <- shares[src, , drop = FALSE]
  rownames(tm) <- labels

  # The checks shown on the workbook's 1.1 sheet, attached to the result
  structure(tm, diagnostics = list(
    ipf_iterations = max_iter,
    ipf_max_col_error = max_err,
    ipf_status = if (max_err <= tolerance) "Converged" else "Not converged - extend iterations",
    row_sum_range = range(rowSums(tm)),
    unused_migration_columns = length(mig$col_names) - length(regions),
    origins_without_data = sum(den <= 0)
  ))
}


# ---- Step 2: Projection [sheet 1.3] -----------------------------------------

# Projects every LGA forward one year at a time from June 2025 ERP. For each year:
#
#   births      = start population x natural increase rate (births minus deaths)
#   moving out  = start population x (1 - share that stays in the LGA)
#   moving in   = people arriving from other LGAs (start populations x matrix shares)
#   overseas    = this LGA's share of net overseas migration (NOM, see below)
#   natural ERP = start + moving in - moving out + overseas + births
#
# Net overseas migration is apportioned top-down:
#   1. National NOM for the year comes from the Budget 2026-27 sheet.
#   2. It is split across GCCSAs in proportion to each GCCSA's NOM in PROJECTIONS
#      (PROJECTIONS gives the regional pattern, Budget gives the total).
#   3. Each GCCSA's NOM is split across its LGAs by the transition matrix's "Overseas"
#      row (where overseas arrivals settled in the 2021 Census), rescaled to sum to
#      100% within the GCCSA.
#   LGAs outside every projected GCCSA (Other Territories) get no NOM.
#
# Calibration: each GCCSA's target is
#   model GCCSA population in June 2025 x (projected population this year / projected 2024-25)
# so the GCCSA grows at exactly its projected rate. All LGAs in a GCCSA are multiplied
# by the same scaling factor to hit the target, so their relative growth comes from
# the migration and natural increase above. LGAs outside every projected GCCSA
# (Other Territories) are not scaled.
#
# Returns one row per LGA, with the years running across. For each projected year
# the columns are, in this order (e.g. for 2025-26):
#   migration_in.2025-26, migration_out.2025-26, overseas_migration.2025-26,
#   births.2025-26, natural_erp.2025-26, population.2025-26, scaling_factor.2025-26
# migration_in/out are moves between LGAs; overseas_migration is the LGA's net NOM.
# The base year has only population.2024-25 (= June 2025 ERP). Column names contain
# "-", so use backticks or [[ ]] in R, e.g. results$projection[["population.2029-30"]].
#
# gccsa_proj:   GCCSA end-of-year populations (GCCSA x year)
# gccsa_nom:    GCCSA NOM from PROJECTIONS (GCCSA x year), used only for the split
# national_nom: national NOM by year (Budget)
project_population <- function(lgas, tm, gccsa_proj, gccsa_nom, national_nom, n_years = config$n_years) {
  base_year <- colnames(gccsa_proj)[1]
  years <- colnames(gccsa_proj)[-1][seq_len(n_years)]
  if (anyNA(years)) stop("n_years can be at most ", ncol(gccsa_proj) - 1)
  no_nom <- setdiff(years, intersect(colnames(gccsa_nom), names(national_nom)))
  if (length(no_nom)) stop("No NOM for year(s): ", paste(no_nom, collapse = ", "))

  # Pieces of the transition matrix, in LGA order
  internal <- tm[lgas$lga, lgas$lga]          # LGA -> LGA shares
  stay <- diag(internal)                      # share that stays put
  overseas <- tm[config$added_origins, lgas$lga]  # where overseas arrivals settle

  # Which LGAs are calibrated, and their GCCSA's June 2025 total
  calibrated <- lgas$gccsa %in% rownames(gccsa_proj)
  group <- lgas$gccsa[calibrated]
  gccsa_base <- tapply(lgas$erp_2025[calibrated], group, sum)[rownames(gccsa_proj)]
  missing <- rownames(gccsa_proj)[is.na(gccsa_base)]
  if (length(missing)) stop("No LGAs assigned to GCCSA(s): ", paste(missing, collapse = ", "))
  id_cols <- c("code", "lga", "state", "gccsa", "sa4", "cleanaway_region")

  # Each calibrated LGA's share of its GCCSA's NOM: the Census "Overseas" shares,
  # rescaled to sum to 1 within each GCCSA. Fixed across years.
  group_total <- tapply(overseas[calibrated], group, sum)
  if (any(group_total <= 0)) stop("No Census overseas arrivals in: ",
                                  paste(names(group_total)[group_total <= 0], collapse = ", "))
  nom_share <- rep(0, length(overseas))
  nom_share[calibrated] <- overseas[calibrated] / group_total[group]
  gccsa_nom <- gccsa_nom[rownames(gccsa_proj), , drop = FALSE]

  pop <- lgas$erp_2025
  res <- lgas[id_cols]
  res[[paste0("population.", base_year)]] <- pop
  for (y in years) {
    target <- gccsa_base * gccsa_proj[, y] / gccsa_proj[, base_year]
    births <- pop * lgas$nat_inc_rate
    # NOM: Budget national total -> GCCSAs (by PROJECTIONS NOM) -> LGAs (by Census shares)
    nom_gccsa <- national_nom[[y]] * gccsa_nom[, y] / sum(gccsa_nom[, y])
    nom_lga <- rep(0, length(pop))
    nom_lga[calibrated] <- nom_gccsa[group] * nom_share[calibrated]
    # crossprod(internal, pop)[B] = sum over A of pop[A] * share(A -> B); this
    # includes people who stayed, so take them back off
    mig_in <- drop(crossprod(internal, pop)) - pop * stay
    mig_out <- pop * (1 - stay)
    natural <- pop + mig_in - mig_out + nom_lga + births
    # One scaling factor per GCCSA, applied to each of its LGAs; 1 for uncalibrated LGAs
    scale <- rep(1, length(pop))
    scale[calibrated] <- (target / tapply(natural[calibrated], group, sum)[names(target)])[group]
    pop <- natural * scale  # next year starts from this year's result
    # Append this year's columns, named <variable>.<year>
    this_year <- list(migration_in = mig_in, migration_out = mig_out, overseas_migration = nom_lga,
                      births = births, natural_erp = natural, population = pop,
                      scaling_factor = scale)
    for (v in names(this_year)) res[[paste0(v, ".", y)]] <- this_year[[v]]
  }
  rownames(res) <- NULL
  res
}

# Years in a projection, read off its population.<year> columns (base year first)
projection_years <- function(projection) {
  sub("^population\\.", "", grep("^population\\.", names(projection), value = TRUE))
}


# ---- Step 3: Growth by resolution [sheets 1.4, 1.5] -------------------------

# Column of the projection that identifies an area at each resolution
level_column <- function(level) {
  level <- match.arg(level, LEVELS)
  c(State = "state", GCCSA = "gccsa", "Cleanaway region" = "cleanaway_region", SA4 = "sa4",
    LGA = "code")[[level]]
}

# Population by area and year at the chosen resolution, with:
#   growth_annual     = population / previous year's population - 1
#   growth_cumulative = population / 2024-25 population - 1
# Areas above LGA level are summed first, then growth is calculated, so large
# LGAs weigh more than small ones.
population_table <- function(level = "LGA", projection = results$projection) {
  key <- level_column(level)
  # Stack the population.<year> columns into one long column, then sum by area and year
  years <- projection_years(projection)
  long <- data.frame(
    area = rep(projection[[key]], length(years)),
    year = rep(years, each = nrow(projection)),
    population = unlist(projection[paste0("population.", years)], use.names = FALSE)
  )
  agg <- aggregate(long["population"], by = long[c("area", "year")], FUN = sum)
  # LGAs are keyed by code; show their name alongside
  if (key == "code") agg$name <- projection$lga[match(agg$area, projection$code)] else agg$name <- agg$area
  agg <- agg[order(agg$area, agg$year), ]
  base <- agg$population[agg$year == years[1]][match(agg$area, agg$area[agg$year == years[1]])]
  prev <- ave(agg$population, agg$area, FUN = function(p) c(NA, head(p, -1)))
  agg$growth_annual <- agg$population / prev - 1
  agg$growth_cumulative <- agg$population / base - 1
  rownames(agg) <- NULL
  agg[c("area", "name", "year", "population", "growth_annual", "growth_cumulative")]
}


# ---- Maps -------------------------------------------------------------------

# Shapes are slow to load and merge, so each resolution's shapes are built once per
# session and kept here
.geom_cache <- new.env()

# LGA shapes, keyed by LGA code. Projected to Australian Albers (EPSG:3577, metres)
# so simplifying and merging work in metres, and simplified to ~500 m because full
# detail is far finer than a national map can show.
lga_geometry <- function() {
  if (is.null(.geom_cache$lga)) {
    g <- sf::st_read(config$lga_shp, quiet = TRUE)
    g <- g[!sf::st_is_empty(g), c("LGA_CODE26", "geometry")]  # drop non-spatial rows (no usual address etc.)
    g <- sf::st_transform(g, 3577)
    g <- sf::st_simplify(sf::st_make_valid(g), preserveTopology = TRUE, dTolerance = 500)
    .geom_cache$lga <- g
  }
  .geom_cache$lga
}

# Shapes at the chosen resolution. Above LGA level, the LGA shapes are merged by the
# same LGA -> area assignment the numbers use, so map and table always agree.
area_geometry <- function(level) {
  key <- level_column(level)
  if (is.null(.geom_cache[[key]])) {
    g <- lga_geometry()
    lgas <- results$inputs$lgas
    g$area <- lgas[[key]][match(g$LGA_CODE26, lgas$code)]
    g <- g[!is.na(g$area), ]
    if (key != "code") {
      geom <- sf::st_geometry(g)
      parts <- split(seq_along(geom), g$area)
      g <- sf::st_sf(area = names(parts),
                     geometry = do.call(c, lapply(parts, function(i) sf::st_union(geom[i]))))
    }
    .geom_cache[[key]] <- g[c("area", "geometry")]
  }
  .geom_cache[[key]]
}

# Choropleth of population growth. Blue = growth, red = decline, grey = about zero;
# the colour scale is symmetric around 0 so equal shades mean equal magnitudes.
#   level:   "State", "GCCSA", "Cleanaway region", "SA4" or "LGA"
#   year:    projection year, e.g. "2026-27"
#   measure: "annual" (growth over the previous year) or "cumulative" (since 2024-25)
#   states:  optional state name(s) to zoom to, e.g. c("Victoria", "Tasmania")
plot_growth_map <- function(level = "LGA", year = "2025-26", measure = c("annual", "cumulative"),
                            states = NULL) {
  measure <- match.arg(measure)
  tab <- population_table(level)
  if (!year %in% tab$year[tab$year != "2024-25"])
    stop("year must be one of: ", paste(setdiff(unique(tab$year), "2024-25"), collapse = ", "))
  tab <- tab[tab$year == year, ]
  tab$growth <- tab[[paste0("growth_", measure)]]

  g <- area_geometry(level)
  g <- merge(g, tab[c("area", "growth")], by = "area")
  if (!is.null(states)) {
    # Keep areas with at least one LGA in the chosen state(s), and zoom to them
    lgas <- results$inputs$lgas
    keep <- unique(lgas[[level_column(level)]][lgas$state %in% states])
    g <- g[g$area %in% keep, ]
    bbox <- sf::st_bbox(g)
  } else {
    # Mainland + Tasmania; leaves Christmas, Cocos and Norfolk islands out of view
    bbox <- sf::st_bbox(sf::st_transform(sf::st_as_sfc(sf::st_bbox(
      c(xmin = 112, xmax = 154.5, ymin = -44, ymax = -9.5), crs = 4326)), 3577))
  }

  lim <- max(abs(g$growth), na.rm = TRUE) * c(-1, 1)
  title_measure <- if (measure == "annual") "Year-on-year population growth" else "Population growth since 2024-25"
  ggplot2::ggplot(g) +
    ggplot2::geom_sf(ggplot2::aes(fill = growth), colour = "#fcfcfb", linewidth = 0.1) +
    ggplot2::scale_fill_gradient2(
      low = "#c43c3b", mid = "#f0efec", high = "#184f95", midpoint = 0, limits = lim,
      labels = function(x) sprintf("%+.1f%%", 100 * x), name = NULL
    ) +
    ggplot2::coord_sf(xlim = as.numeric(bbox[c("xmin", "xmax")]), ylim = as.numeric(bbox[c("ymin", "ymax")]),
                      datum = NA) +
    ggplot2::labs(title = paste0(title_measure, ", ", year), subtitle = paste("By", level)) +
    ggplot2::theme_void(base_size = 11) +
    ggplot2::theme(legend.position = "right", legend.key.height = ggplot2::unit(1.6, "cm"),
                   plot.background = ggplot2::element_rect(fill = "#fcfcfb", colour = NA))
}


# ---- Run --------------------------------------------------------------------

# Reads raw_data, builds the transition matrix, runs the projection and prints the
# key checks. Returns everything, so you can inspect any step:
#   results$inputs$lgas            the LGA table (regions, rates, starting ERP)
#   results$inputs$nat_inc_rates   annual natural increase rate per LGA and year
#   results$transition_matrix      the shares matrix (diagnostics in attr(, "diagnostics"))
#   results$projection             one row per LGA; years across, e.g. births.2025-26
run_model <- function(raw = read_raw(), n_years = config$n_years) {
  inputs <- prepare_inputs(raw)
  tm <- build_transition_matrix(inputs$migration, inputs$lgas$lga)
  projection <- project_population(inputs$lgas, tm, inputs$gccsa_projections, inputs$gccsa_nom,
                                   inputs$national_nom, n_years)
  d <- attr(tm, "diagnostics")
  message("Natural increase: average of ", paste(inputs$nat_inc_years_used, collapse = ", "))
  message(sprintf("Transition matrix: %d x %d, IPF %s (max column error %.2g), row sums %.6f-%.6f",
                  nrow(tm), ncol(tm), d$ipf_status, d$ipf_max_col_error, d$row_sum_range[1], d$row_sum_range[2]))
  last_year <- tail(projection_years(projection), 1)
  message(sprintf("Projected %d LGAs to %s; national total %s", nrow(projection), last_year,
                  format(round(sum(projection[[paste0("population.", last_year)]])), big.mark = ",")))
  list(inputs = inputs, transition_matrix = tm, projection = projection)
}

# Saves, for each resolution in config$plot_levels:
#   outputs/population_<level>.csv                       population and growth, every area and year
#   outputs/growth_<measure>_<level>[_<states>]_<year>.png   one map per year and measure
# When run interactively (e.g. RStudio), each map also shows in the plot pane.
make_outputs <- function(cfg = config) {
  dir.create(cfg$output_dir, showWarnings = FALSE)
  years <- projection_years(results$projection)[-1]  # projected years (not the base year)
  if (!identical(cfg$plot_years, "all")) {
    bad <- setdiff(cfg$plot_years, years)
    if (length(bad)) stop("plot_years not in projection: ", paste(bad, collapse = ", "))
    years <- cfg$plot_years
  }
  file_part <- function(x) gsub("[^A-Za-z0-9-]+", "_", x)  # safe for file names
  zoom <- if (is.null(cfg$plot_states)) "" else paste0("_", file_part(paste(cfg$plot_states, collapse = "-")))

  for (level in cfg$plot_levels) {
    csv <- file.path(cfg$output_dir, paste0("population_", file_part(level), ".csv"))
    write.csv(population_table(level), csv, row.names = FALSE)
    message("Wrote ", csv)
    for (measure in cfg$plot_measures) for (year in years) {
      p <- plot_growth_map(level, year, measure, cfg$plot_states)
      png <- file.path(cfg$output_dir,
                       paste0("growth_", measure, "_", file_part(level), zoom, "_", year, ".png"))
      ggplot2::ggsave(png, p, width = cfg$plot_width, height = cfg$plot_height, dpi = cfg$plot_dpi,
                      bg = "#fcfcfb")
      if (interactive()) print(p)
      message("Wrote ", png)
    }
  }
}

# Running the script does everything. (Set options(popgrowth.skip_run = TRUE)
# before sourcing to load the functions without running.)
if (!isTRUE(getOption("popgrowth.skip_run"))) {
  results <- run_model()
  make_outputs()
}

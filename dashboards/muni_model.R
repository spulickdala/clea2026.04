# =============================================================================
# Muni + Dwelling model: hybrid and dwelling-gravity runs in R
# =============================================================================
# Reads "model/261116 CLEA2026-04 Muni + Dwelling Growth Benchmark.xlsx" and re-runs
# the workbook's sheet 3E (hybrid model) for every LGA. Other runs swap the internal
# migration step for a dwelling-gravity version (RAS/IPF on the transition matrix, arrival
# targets raised by gamma x capacity uplift).
# Natural increase, net overseas migration and the GCCSA budget calibration are
# identical in both runs. Needs readxl.

project_root <- local({
  d <- normalizePath(getwd())
  while (!dir.exists(file.path(d, "model")) && dirname(d) != d) d <- dirname(d)
  d
})
model_xlsx <- file.path(project_root, "model", "261116 CLEA2026-04 Muni + Dwelling Growth Benchmark.xlsx")
lga_shp <- file.path(project_root, "data", "shapefiles", "LGA_2026_AUST_SHP_GDA2020", "LGA_2026_AUST_GDA2020.shp")

N_YEARS <- 5
FY_LABELS <- c("2025-26", "2026-27", "2027-28", "2028-29", "2029-30")
BASE_YEAR <- "2024-25"

# Sheet as a character matrix with sheet rows/columns preserved (A1 = [1, 1])
read_sheet <- function(sheet, rows, cols) {
  as.matrix(readxl::read_excel(model_xlsx, sheet = sheet, range = readxl::cell_limits(c(1, 1), c(rows, cols)),
                               col_names = FALSE, col_types = "text", .name_repair = "minimal"))
}
num <- function(x) suppressWarnings(as.numeric(x))

load_inputs <- function() {
  a <- read_sheet("3A Muni LGA base", 553, 17)
  lga <- data.frame(code = trimws(a[6:553, 2]), name = a[6:553, 3], State = a[6:553, 4], SA4 = a[6:553, 5],
                    GCCSA = a[6:553, 6], CI = a[6:553, 7], Health = a[6:553, 8], erp = num(a[6:553, 9]),
                    open = num(a[6:553, 11]), nom_share = num(a[6:553, 17]), stringsAsFactors = FALSE)
  ni <- matrix(num(a[6:553, 12:15]), ncol = 4)  # actual natural increase, four years
  if (!grepl("^Natural increase", a[5, 12]) || !grepl("share", a[5, 17], ignore.case = TRUE))
    stop("3A layout changed: check columns L:O and Q")

  d <- read_sheet("3D Muni annual rates", 553, 556)
  if (!identical(unname(trimws(d[6:553, 2])), unname(lga$code))) stop("3D rows are not in 3A order")
  stay <- num(d[6:553, 5])
  A <- matrix(num(d[6:553, 9:556]), nrow = 548)  # annual transition rates, origin x destination
  if (anyNA(A)) stop("Blank values in 3D matrix")

  b <- read_sheet("3B Muni budget", 41, 9)
  budget_start <- b[6:21, 2]
  gc <- b[6:21, 2]
  target <- matrix(num(b[6:21, 5:9]), ncol = 5)       # start + natural increase + net internal migration
  nom_b <- matrix(num(b[26:41, 5:9]), ncol = 5)       # budget net overseas migration
  if (!identical(unname(b[26:41, 2]), unname(gc))) stop("3B GCCSA order differs between tables")
  rownames(target) <- rownames(nom_b) <- gc

  j <- read_sheet("3J Projected capacity", 554, 44)
  if (!isTRUE(unname(j[3, 40]) == "All types") || !isTRUE(unname(j[5, 40]) == "2025-2026")) stop("3J layout changed: column AN")
  uplift <- data.frame(code = trimws(j[7:554, 2]), uplift_2025 = num(j[7:554, 40]),
                       uplift = matrix(num(j[7:554, 40:44]), ncol = 5), stringsAsFactors = FALSE)
  if (anyNA(match(lga$code, uplift$code))) stop("3J is missing LGAs")
  lga$uplift <- uplift$uplift_2025[match(lga$code, uplift$code)]

  list(lga = lga, simple = load_simple(lga), uplift = as.matrix(uplift[match(lga$code, uplift$code), 3:7]), ni = ni, stay = stay, A = A, target = target, nom_budget = nom_b, gccsa = gc)
}

# Simple indicator, no pipeline: dwelling approvals in the financial year (3I annual approvals, actual to
# 2025-26 then the workbook's linear trend) x residents per dwelling by type (3J), summed over
# houses, townhouses and apartments. No lags, abandonment or completion timing.
# Returns an LGA x 12 matrix for 2018-19 to 2029-30 (columns 8 to 12 are the forecast years).
load_simple <- function(lga) {
  m <- read_sheet("3I Projected dwellings", 1761, 334)
  if (!isTRUE(unname(m[115, 35]) == "2018-2019") || !isTRUE(unname(m[115, 46]) == "2029-2030"))
    stop("3I layout changed: annual approvals columns AI:AT")
  rows <- 118:1761
  code <- trimws(m[rows, 2]); type <- match(m[rows, 5], c("Houses", "Townhouses", "Apartments"))
  appr <- matrix(num(m[rows, 35:46]), nrow = length(rows)); appr[is.na(appr)] <- 0
  j <- read_sheet("3J Projected capacity", 554, 44)
  rpd <- num(j[7:554, 7:9])[cbind(match(code, trimws(j[7:554, 2])), type)]
  rowsum(appr * rpd, code)[lga$code, , drop = FALSE]
}

# Natural increase for year k (5..9): linear trend of the four actual years (FORECAST.LINEAR)
nat_increase <- function(ni, k) {
  x <- 1:4
  apply(ni, 1, function(y) { s <- sum((x - mean(x)) * (y - mean(y))) / sum((x - mean(x))^2); mean(y) + s * (k - mean(x)) })
}

# Row/column balancing (RAS / IPF) of a flow matrix F (zero diagonal) to row sums r and column sums cc.
# Zero seed cells stay zero. Returns the balanced matrix and the largest remaining margin error.
ras <- function(F, r, cc, tol = 1e-9, max_iter = 500) {
  for (it in seq_len(max_iter)) {
    rs <- rowSums(F); F <- F * ifelse(rs > 0, r / rs, 0)
    cs <- colSums(F); F <- sweep(F, 2, ifelse(cs > 0, cc / cs, 0), `*`)
    err <- max(abs(rowSums(F) - r))
    if (err < tol * max(1, max(r))) break
  }
  list(F = F, err = err, iter = it)
}

# Net internal migration for one year given start populations S.
#   departures_i = S_i (1 - stay_i) in every method (the diagonal of the 3D matrix is left out of the flows)
#   hybrid:  arrivals_j = sum_i S_i A_ij  (workbook 3E)
#   gravity: arrival targets = (1 - gamma) x hybrid arrivals + gamma x total departures x (uplift_j / total uplift),
#            i.e. a blend of the matrix's arrivals and arrivals allocated purely by new capacity (3J, residents).
#            Targets sum to total departures; flows are RAS-balanced to (departures, targets).
#            gamma = 0 is the hybrid; gamma = 1 is 100% indicator-driven.
#   If `eligible` (logical) is given, only those LGAs are re-allocated: the others keep their hybrid arrivals and
#   the capacity weight is shared out among the eligible LGAs' hybrid arrivals total.
internal_migration <- function(S, A, uplift = NULL, gamma = 1, eligible = NULL) {
  F <- S * A; diag(F) <- 0                    # flows from i to j
  dep <- rowSums(F)
  arr <- colSums(F)
  if (is.null(uplift)) return(list(dep = dep, arr = arr, nim = arr - dep))
  if (is.null(eligible)) eligible <- rep(TRUE, length(S))
  tgt <- arr
  tgt[eligible] <- (1 - gamma) * arr[eligible] + gamma * sum(arr[eligible]) * uplift[eligible] / sum(uplift[eligible])
  r <- ras(F, dep, tgt)
  arr2 <- colSums(r$F)
  list(dep = dep, arr = arr2, nim = arr2 - dep, err = r$err, iter = r$iter)
}

# Full run. variant: "hybrid", "fixed" (2025-26 uplift used in every year) or
# "rolling" (each year's own uplift, 3J) or "simple" (each year's approvals x residents per dwelling) or "approvals_fixed" (2025-26 approvals x residents
# per dwelling in every year, no trend). min_pop > 0 limits the re-allocation to LGAs with at least that start population. Returns a long table:
# code, year, start, nat, int, cal, nom, end
run_model <- function(inp, variant = "hybrid", gamma = 1, min_pop = 0) {
  lga <- inp$lga
  S <- lga$open
  out <- vector("list", N_YEARS)
  for (k in seq_len(N_YEARS)) {
    nat <- nat_increase(inp$ni, 4 + k)
    up <- switch(variant, hybrid = NULL, fixed = lga$uplift, rolling = inp$uplift[, k],
                simple = inp$simple[, 7 + k],
                approvals_fixed = inp$simple[, 8])         # 2025-26 approvals x residents per dwelling, every year
    im <- internal_migration(S, inp$A, up, gamma, if (min_pop > 0) S >= min_pop else NULL)
    pre <- S + nat + im$nim
    g <- match(lga$GCCSA, inp$gccsa)
    tgt <- ifelse(is.na(g), NA, inp$target[cbind(g, k)])
    sums <- tapply(pre, lga$GCCSA, sum)
    factor <- ifelse(is.na(tgt), 1, tgt / sums[lga$GCCSA])
    adj <- pre * factor
    nom_target <- inp$nom_budget[cbind(g, k)]
    nom <- lga$nom_share * ifelse(is.na(nom_target), 0, nom_target)  # no budget NOM for Other Territories
    end <- adj + nom
    out[[k]] <- data.frame(code = lga$code, year = FY_LABELS[k], start = S, nat = nat, int = im$nim,
                           cal = adj - pre, nom = nom, end = end, stringsAsFactors = FALSE)
    S <- end
  }
  do.call(rbind, out)
}


# ---- Backtest ---------------------------------------------------------------

# History 2021-22 to 2024-25: actual ERP at the start of each year, actual net internal migration
# (I7: internal arrivals less departures), and capacity uplift = estimated completions by dwelling type
# (3I monthly grid, summed to financial years) x residents per dwelling (3J), as in 3J.
HIST_YEARS <- c("2021-22", "2022-23", "2023-24", "2024-25")
load_history <- function(lga) {
  i7 <- read_sheet("I7 Muni LGA data", 600, 72)
  r <- which(grepl("^[0-9]+$", trimws(i7[, 3])))
  ix <- match(lga$code, trimws(i7[r, 3]))
  if (anyNA(ix)) stop("I7 is missing LGAs")
  col <- function(j) num(i7[r[ix], j])
  if (!grepl("population 2021$", i7[5, 27]) || !grepl("^Internal arrivals 2021-22", i7[5, 39]) ||
      !grepl("^Internal departures 2024-25", i7[5, 67])) stop("I7 layout changed")
  erp <- sapply(27:30, col)                                      # 30 June 2021 to 2024
  nim <- sapply(c(39, 48, 57, 66), function(j) col(j) - col(j + 1))

  m <- read_sheet("3I Projected dwellings", 1761, 334)
  rows <- 118:1761
  code <- trimws(m[rows, 2]); type <- m[rows, 5]
  fy <- num(m[116, 191:334])                                     # 1 = 2018-19, 4 = 2021-22 ... 7 = 2024-25
  comp <- matrix(num(m[rows, 191:334]), nrow = length(rows)); comp[is.na(comp)] <- 0
  per_fy <- sapply(4:7, function(f) rowSums(comp[, fy == f, drop = FALSE]))
  j <- read_sheet("3J Projected capacity", 554, 44)
  jx <- match(code, trimws(j[7:554, 2]))
  rpd <- cbind(Houses = 7, Townhouses = 8, Apartments = 9)[, match(type, c("Houses", "Townhouses", "Apartments"))]
  rpd <- num(j[7:554, 7:9])[cbind(jx, match(type, c("Houses", "Townhouses", "Apartments")))]
  up <- rowsum(per_fy * rpd, code)[lga$code, , drop = FALSE]
  list(erp = erp, nim = nim, uplift = up, simple = load_simple(lga)[, 4:7])
}

# Backtest of one-step-ahead net internal migration: each year starts from the actual ERP and uses that
# year's indicator (rolling) or, if `fixed_col` is given, the indicator of that history year in every year.
# `years` picks the scored years (1 = 2021-22 ... 4 = 2024-25); `min_pop` limits both the re-allocation and the
# scored LGAs to those with at least that start population. gamma = 0 is the hybrid.
# Returns the errors in persons and as a rate (error / start population).
backtest_errors <- function(gamma, inp, hist, indicator = "uplift", years = 1:4, min_pop = 0, fixed_col = NULL) {
  out <- lapply(years, function(t) {
    S <- hist$erp[, t]
    ind <- hist[[indicator]][, if (is.null(fixed_col)) t else fixed_col]
    el <- if (min_pop > 0) S >= min_pop else NULL
    e <- internal_migration(S, inp$A, ind, gamma, el)$nim - hist$nim[, t]
    keep <- if (is.null(el)) rep(TRUE, length(S)) else el
    list(persons = e[keep], rate = (e / S)[keep])
  })
  list(persons = unlist(lapply(out, `[[`, "persons")), rate = unlist(lapply(out, `[[`, "rate")))
}
backtest_loss <- function(gamma, inp, hist, metric = c("mae", "rmse"), indicator = "uplift", ...) {
  metric <- match.arg(metric)
  e <- backtest_errors(gamma, inp, hist, indicator, ...)$persons
  if (metric == "mae") mean(abs(e)) else sqrt(mean(e^2))
}
# Fit gamma by minimising backtest RMSE (large misallocations count most). MAE is reported alongside.
# The result is cached next to the workbook's timestamp, since each fit takes about 20 seconds.
fit_gamma <- function(inp, hist, upper = 1) {
  key <- paste(file.mtime(model_xlsx), file.mtime(file.path(project_root, "dashboards", "muni_model.R")))
  cache <- file.path(project_root, "dashboards", "backtest_cache.rds")
  if (file.exists(cache)) { x <- readRDS(cache); if (identical(x$key, key)) return(x) }
  grid <- c(0, 0.05, 0.1, 0.2, 0.5, 1)
  one <- function(indicator) {
    opt <- optimize(backtest_loss, c(0, upper), inp = inp, hist = hist, metric = "rmse", tol = 0.005,
                    indicator = indicator)
    g <- data.frame(gamma = grid,
                    mae = sapply(grid, backtest_loss, inp = inp, hist = hist, indicator = indicator),
                    rmse = sapply(grid, backtest_loss, inp = inp, hist = hist, metric = "rmse", indicator = indicator))
    list(gamma = opt$minimum, rmse = opt$objective,
         mae = backtest_loss(opt$minimum, inp, hist, indicator = indicator), grid = g)
  }
  # Fixed 2025-26-style approvals indicator, LGAs of 20k+ only, scored on 2022-23 to 2024-25 (2021-22 is
  # post-Covid regional boom, and is used only as the frozen indicator year). Compared with the hybrid and
  # with the rolling approvals indicator on the same LGA-years.
  A20 <- list(years = 2:4, min_pop = 20000)
  fx <- function(g, metric = "rmse") sqrt(mean(do.call(backtest_errors, c(list(g, inp, hist, "simple", fixed_col = 1), A20))[[
    if (metric == "rmse") "persons" else "rate"]]^2))
  optp <- optimize(fx, c(0, upper), tol = 0.005)
  optr <- optimize(function(g) fx(g, "rate"), c(0, upper), tol = 0.002)
  roll <- function(g, m = "persons") sqrt(mean(do.call(backtest_errors, c(list(g, inp, hist, "simple"), A20))[[m]]^2))
  optroll <- optimize(roll, c(0, upper), tol = 0.005)
  g20 <- c(0, 0.05, 0.1, 0.2, 0.5, 1)
  fixed20 <- list(gamma = optp$minimum, rmse = optp$objective, rmse_hybrid = fx(0),
                  rate_bp = 1e4 * fx(optp$minimum, "rate"), rate_bp_hybrid = 1e4 * fx(0, "rate"),
                  gamma_rate = optr$minimum, rate_bp_best = 1e4 * optr$objective,
                  gamma_rolling = optroll$minimum, rmse_rolling = optroll$objective,
                  n = length(do.call(backtest_errors, c(list(0, inp, hist, "simple", fixed_col = 1), A20))$persons),
                  grid = data.frame(gamma = g20, rmse = sapply(g20, fx), rate_bp = 1e4 * sapply(g20, fx, metric = "rate")))
  x <- c(one("uplift"), list(key = key, simple = one("simple"), fixed20 = fixed20))   # top level = pipeline indicator
  saveRDS(x, cache)
  x
}

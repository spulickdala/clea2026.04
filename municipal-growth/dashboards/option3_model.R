# =============================================================================
# Option 3 model (workbook sheet 3K): dwelling-completions index scaled to GCCSA budget population
# =============================================================================
# Re-runs sheet 3K for every LGA. Each year:
#   completions   = approvals from the financial year the lag points back to, less abandonment, by dwelling type
#                   (lag = approval to completion, I13 + I14, by state and type; approvals are I17 actuals to 2025-26 and a
#                   within-LGA linear trend after, as laid out in 3K)
#   added         = sum over types of completions x residents per dwelling, which starts at the 2021 Census rate (by SA4
#                   and type) and moves each year by the 2016 to 2021 annual change, floored at D569
#   index         = last year's scaled population + added
#   scaled        = index x GCCSA scale factor, where the scale factor makes each GCCSA's total equal the budget
#                   total population at year end (3B: start + natural increase + net internal migration, plus net overseas migration)
# There is no natural increase or migration step of its own. Needs muni_model.R (read_sheet, num, load_inputs).

TYPES <- c("Houses", "Townhouses", "Apartments")

load_option3 <- function(inp) {
  k <- read_sheet("3K Option 3", 569, 116)
  if (!isTRUE(unname(k[5, 7]) == "Base population 2024-25") || !isTRUE(unname(k[4, 59]) == "2025-26 (FY26)") ||
      !isTRUE(unname(k[3, 22]) == "2019") || !isTRUE(unname(k[3, 33]) == "2030") ||
      !isTRUE(unname(k[5, 59]) == "Houses completed") || !isTRUE(unname(k[5, 65]) == "Added population") ||
      !isTRUE(unname(k[5, 68]) == "Scaled population") || !grepl("^Annual change in residents", k[4, 12]) ||
      !grepl("^Approval to completion lag", k[4, 15]) || !grepl("^Abandonment", k[4, 18]) ||
      !grepl("^Reference point", k[566, 3]) || !grepl("^Years between", k[567, 3]) ||
      !grepl("^Financial year of the 2021", k[568, 3]) || !grepl("^Minimum residents", k[569, 3]))
    stop("3K layout changed: check the header rows, columns and the parameters in rows 566 to 569")
  rows <- 6:553
  if (!identical(unname(trimws(k[rows, 2])), unname(inp$lga$code))) stop("3K rows are not in 3A order")
  par <- num(k[566:569, 4])
  if (anyNA(par)) stop("3K parameters (D566:D569) not found")
  list(base = num(k[rows, 7]),
       rpd = matrix(num(k[rows, 9:11]), ncol = 3),     # residents per dwelling, 2021 Census: houses, townhouses, apartments
       rpd_chg = matrix(num(k[rows, 12:14]), ncol = 3), # annual change in residents per dwelling, 2016 to 2021
       lag = matrix(num(k[rows, 15:17]), ncol = 3),     # approval to completion lag, years
       aband = matrix(num(k[rows, 18:20]), ncol = 3),   # abandonment rate
       appr = lapply(0:2, function(t) matrix(num(k[rows, (22 + 12 * t):(33 + 12 * t)]), ncol = 12)),  # 2019 .. 2030
       ref = par[1], rpd_base_year = par[3], rpd_floor = par[4],
       sheet = list(scaled = sapply(seq(68, 108, 10), function(c) num(k[rows, c])),
                    added = sapply(seq(65, 105, 10), function(c) num(k[rows, c])),
                    rpd = lapply(0:4, function(b) matrix(num(k[rows, (62 + 10 * b):(64 + 10 * b)]), ncol = 3))))
}

# Long table, one row per LGA and year: start (last year's scaled population), completions by type, approvals used
# (gross, and the financial year they were lodged in), residents per dwelling by type for the year, added population,
# index, scale factor, scaling adjustment, end.
run_option3 <- function(inp, o3) {
  lga <- inp$lga
  n <- nrow(lga)
  g <- match(lga$GCCSA, inp$gccsa)
  S <- o3$base
  out <- vector("list", N_YEARS)
  for (k in seq_len(N_YEARS)) {
    y <- 2025 + k                                            # financial year end (2026 = 2025-26)
    comp <- used <- ayr <- vector("list", 3)
    rpd <- matrix(pmax(o3$rpd_floor, o3$rpd + o3$rpd_chg * (y - o3$rpd_base_year)), ncol = 3)   # trend from the 2021 Census rate
    for (t in 1:3) {
      yr <- floor(round(y - (1 - o3$ref) - o3$lag[, t], 6)) + 1   # approvals year (end year) that completes this year
      col <- yr - 2018
      if (any(col < 1 | col > 12)) stop("Approvals year outside 2019 to 2030")
      used[[t]] <- o3$appr[[t]][cbind(seq_len(n), col)]
      comp[[t]] <- used[[t]] * (1 - o3$aband[, t])
      ayr[[t]] <- yr
    }
    added <- comp[[1]] * rpd[, 1] + comp[[2]] * rpd[, 2] + comp[[3]] * rpd[, 3]
    index <- S + added
    tgt <- ifelse(is.na(g), NA, inp$target[cbind(g, k)] + inp$nom_budget[cbind(g, k)])
    sums <- tapply(index, lga$GCCSA, sum)
    factor <- ifelse(is.na(tgt), 1, tgt / sums[lga$GCCSA])    # no budget for Other Territories: left as is
    end <- index * factor
    out[[k]] <- data.frame(code = lga$code, year = FY_LABELS[k], start = S,
                           dw_h = comp[[1]], dw_t = comp[[2]], dw_a = comp[[3]],
                           ap_h = used[[1]], ap_t = used[[2]], ap_a = used[[3]],
                           ay_h = ayr[[1]], ay_t = ayr[[2]], ay_a = ayr[[3]],
                           rp_h = rpd[, 1], rp_t = rpd[, 2], rp_a = rpd[, 3],
                           added = added, index = index, factor = as.numeric(factor), adj = end - index, end = end,
                           stringsAsFactors = FALSE)
    S <- end
  }
  do.call(rbind, out)
}

# Largest difference from the workbook's own 3K results (scaled population, added population and residents per
# dwelling by type, all five years)
check_option3 <- function(r, o3) {
  mine <- sapply(FY_LABELS, function(y) r$end[r$year == y])
  mine_add <- sapply(FY_LABELS, function(y) r$added[r$year == y])
  rp <- max(sapply(seq_along(FY_LABELS), function(k) {
    x <- r[r$year == FY_LABELS[k], c("rp_h", "rp_t", "rp_a")]
    max(abs(as.matrix(x) - o3$sheet$rpd[[k]]), na.rm = TRUE)
  }))
  max(abs(mine - o3$sheet$scaled), abs(mine_add - o3$sheet$added), rp, na.rm = TRUE)
}

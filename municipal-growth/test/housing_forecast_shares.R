# =============================================================================
# Phase 3: housing-based shares of SA4 growth, FY26-FY30, blended with Hybrid (alpha = 0.75)
# =============================================================================
# Run from the project folder, after housing_pipeline.R:  Rscript test/housing_forecast_shares.R
#
# Inputs: test/outputs/pipeline_cache.rds (approvals + ABS parameters), forecasts/261110 ... v4.xlsx sheet 3G
#         (Hybrid population by LGA; checked against v3 sheet 3.3), test/housing_test.rds (ERP, SA4).
# Output: test/outputs/forecast_shares_lga.csv, forecast_shares_checks.txt, forecast_shares_summary.md
#
# ASSUMPTIONS (in addition to those in housing_pipeline.R)
#  F1. Approvals Jul 2018-Jun 2026 are observed. Later quarters use each LGA x type's average monthly approvals
#      over the last FLAT_MONTHS months to June 2026, held flat (same idea as predictor C in the backtest).
#  F2. ABS lag and abandonment parameters: each approval keeps its own FY's parameters; flat-assumption approvals use FY2026's.
#  F3. As in the backtest, only LGAs with ERP >= MIN_POP at June 2025 take part in the blend. Their Hybrid growth is re-shared
#      using alpha * housing share + (1 - alpha) * Hybrid share. Smaller LGAs keep Hybrid growth, so SA4 totals are unchanged.
#  F4. If the SA4's Hybrid growth (participating LGAs) in a year is <= MIN_GROWTH people, or fewer than 2 LGAs participate,
#      or the SA4 has no expected completions, the SA4-year keeps Hybrid's numbers (shares are unstable or undefined).
options(width = 200, stringsAsFactors = FALSE)
suppressMessages(library(readxl))
OUT <- "test/outputs/"
ALPHA <- 0.75; FLAT_MONTHS <- 12; MIN_POP <- 5000; MIN_GROWTH <- 500
chk <- character(); say <- function(...) { s <- paste0(...); cat(s, "\n"); chk <<- c(chk, s) }
cache <- readRDS(paste0(OUT, "pipeline_cache.rds")); mon <- cache$mon; par <- cache$par; SPREAD <- cache$SPREAD
FYS <- 2026:2030

# ---- Hybrid forecasts (v4 3G), cross-checked with v3 3.3 ------------------------------------
f4 <- "forecasts/261110 CLEA2026-04 Growth benchmark forecasts FY28-30 v4.xlsx"
x <- as.matrix(read_excel(f4, sheet = "3G Muni LGA results", range = "B1:N700", col_names = FALSE, col_types = "text", .name_repair = "minimal"))
hr <- which(x[, 1] == "LGA code (2025)")[1]
hy <- x[(hr + 1):nrow(x), ]; hy <- hy[!is.na(hy[, 1]) & grepl("^[0-9]+$", hy[, 1]), ]
# columns B..N: B code, C name, D state, E SA4, F GCCSA, G, H (Cleanaway regions), I FY25 ... N FY30
H <- data.frame(code = hy[, 1], lga = hy[, 2], state = hy[, 3], sa4 = hy[, 4], gccsa = hy[, 5], stringsAsFactors = FALSE)
for (i in 0:5) H[[paste0("pop", 2025 + i)]] <- as.numeric(hy[, 8 + i])
f3 <- "model/20261103 CLEA2026.04 - Muni Growth Benchmarks v3.xlsx"
r3 <- as.matrix(read_excel(f3, sheet = "3.3 Results", range = "B1:S700", col_names = FALSE, col_types = "text", .name_repair = "minimal"))
h3 <- which(r3[, 1] == "LGA code (2025)")[1]; r3 <- r3[(h3 + 1):nrow(r3), ]; r3 <- r3[!is.na(r3[, 1]) & grepl("^[0-9]+$", r3[, 1]), ]
v3 <- data.frame(code = r3[, 1]); for (i in 1:5) v3[[paste0("pop", 2025 + i)]] <- as.numeric(r3[, 7 + 2 * (i - 1) + 1])
m <- merge(H, v3, by = "code", suffixes = c("", ".v3"))
dif <- sapply(2026:2030, function(y) max(abs(m[[paste0("pop", y)]] - m[[paste0("pop", y, ".v3")]])))
say("Check 0. Hybrid v4 (3G) vs v3 (3.3): ", nrow(m), " LGAs in common (v4 has ", nrow(H), "; v3 ", nrow(v3), "); max absolute difference in end-year population FY26-FY30: ",
    paste(round(dif, 6), collapse = ", "))
if (any(dif > 1e-3)) say("   WARNING: v3 and v4 differ; v4 used.")
say("Hybrid LGAs: ", nrow(H), "; Hybrid national population FY25 (adjusted) ", round(sum(H$pop2025)), " -> FY30 ", round(sum(H$pop2030)))

h <- readRDS("test/housing_test.rds")$lgas
H$erp2025 <- h$erp2025[match(H$code, h$code)]
H$part <- !is.na(H$erp2025) & H$erp2025 >= MIN_POP & !is.na(H$sa4) & H$sa4 != ""
say("LGAs taking part in the blend (ERP >= ", MIN_POP, " at June 2025): ", sum(H$part), " of ", nrow(H))

# ---- Pipeline completions FY26-FY30 -------------------------------------------------------------
tri <- function(spread) { k <- -spread:spread; w <- (spread + 1) - abs(k); w / sum(w) }
qidx <- function(q) as.integer(substr(q, 1, 4)) * 4L + as.integer(substr(q, 6, 6)) - 1L
idx2q <- function(i) paste0(i %/% 4L, "Q", i %% 4L + 1L)
fy_of_q <- function(q) as.integer(substr(q, 1, 4)) + (as.integer(substr(q, 6, 6)) >= 3)
qtr_of <- function(m) paste0(substr(m, 1, 4), "Q", (as.integer(substr(m, 6, 7)) - 1) %/% 3 + 1)
mon$qtr <- qtr_of(mon$month); mon$fy <- fy_of_q(mon$qtr)
qa <- aggregate(dwl ~ lga + state + type + qtr + fy, mon, sum)
flat_start <- format(seq(as.Date("2026-06-01"), by = paste0("-", FLAT_MONTHS - 1, " month"), length.out = 2)[2], "%Y-%m")
lastN <- mon[mon$month >= flat_start & mon$month <= "2026-06", ]
avg_m <- aggregate(dwl ~ lga + state + type, lastN, sum); avg_m$dwl <- avg_m$dwl / FLAT_MONTHS
fut <- merge(avg_m, data.frame(qtr = idx2q(qidx("2026Q3"):qidx("2030Q2"))), by = NULL); fut$dwl <- fut$dwl * 3; fut$fy <- 2026   # F2
fut <- fut[, names(qa)]
comp <- function(a) { a$q <- qidx(a$qtr)
  p <- par[match(paste(a$state, a$type, pmin(a$fy, 2026)), paste(par$state, par$type, par$fy_approval)), ]
  keep <- 1 - p$abandon_pct / 100; lag <- round(p$total_lag_q); w <- tri(SPREAD); ks <- -SPREAD:SPREAD
  r <- do.call(rbind, lapply(seq_along(ks), function(i) data.frame(lga = a$lga, comp_q = pmax(a$q + lag + ks[i], a$q), comp = a$dwl * keep * w[i])))
  r$fy <- fy_of_q(idx2q(r$comp_q)); r[r$fy %in% FYS, ] }
cObs <- comp(qa); cAll <- comp(rbind(qa, fut))
say("Flat assumption: average monthly approvals over the ", FLAT_MONTHS, " months to June 2026 (", flat_start, " to 2026-06), held flat from July 2026.")
tot_all <- tapply(cAll$comp, cAll$fy, sum); tot_obs <- tapply(cObs$comp, cObs$fy, sum)
nat <- data.frame(fy = FYS, completions = round(as.numeric(tot_all[as.character(FYS)])), pct_on_flat_assumption = round(100 * (1 - as.numeric(tot_obs[as.character(FYS)]) / as.numeric(tot_all[as.character(FYS)]))))
say("National expected completions, and the share of each year resting on the flat assumption:"); say(paste(capture.output(print(nat, row.names = FALSE)), collapse = "\n"))
ca <- aggregate(comp ~ lga + fy, cAll, sum); co <- aggregate(comp ~ lga + fy, cObs, sum)

# ---- Shares and blend ----------------------------------------------------------------------------------
rows <- list()
for (y in FYS) {
  d <- H; d$fy <- y
  d$pop_start <- d[[paste0("pop", y - 1)]]; d$hybrid_pop <- d[[paste0("pop", y)]]; d$hybrid_growth <- d$hybrid_pop - d$pop_start
  d$completions <- ca$comp[match(paste(d$code, y), paste(ca$lga, ca$fy))]; d$completions[is.na(d$completions)] <- 0
  d$comp_obs <- co$comp[match(paste(d$code, y), paste(co$lga, co$fy))]; d$comp_obs[is.na(d$comp_obs)] <- 0
  d$hybrid_share <- d$housing_share <- d$blended_share <- NA_real_; d$blended_growth <- d$hybrid_growth; d$rule <- "not in blend (small LGA)"
  d$pct_sa4_on_assumption <- NA_real_; d$hybrid_share_extreme <- FALSE
  for (s in unique(d$sa4[d$part])) {
    i <- which(d$part & d$sa4 == s); sa4_h <- sum(d$hybrid_growth[i]); sa4_c <- sum(d$completions[i])
    d$pct_sa4_on_assumption[i] <- if (sa4_c > 0) 100 * (1 - sum(d$comp_obs[i]) / sa4_c) else NA
    if (length(i) < 2) { d$rule[i] <- "single LGA in SA4: Hybrid kept"; next }
    if (sa4_h <= MIN_GROWTH) { d$rule[i] <- "SA4 growth too small: Hybrid kept"; next }
    if (sa4_c <= 0) { d$rule[i] <- "no expected completions: Hybrid kept"; next }
    hs <- d$hybrid_growth[i] / sa4_h; cs <- d$completions[i] / sa4_c; bs <- ALPHA * cs + (1 - ALPHA) * hs
    d$hybrid_share[i] <- hs; d$housing_share[i] <- cs; d$blended_share[i] <- bs
    d$blended_growth[i] <- sa4_h * bs; d$rule[i] <- "blended"; d$hybrid_share_extreme[i] <- any(hs < -0.25 | hs > 1.25)
  }
  rows[[as.character(y)]] <- d
}
D <- do.call(rbind, rows)
# implied population: Hybrid base (FY25) + cumulative blended growth
D <- D[order(D$code, D$fy), ]
D$blended_pop <- ave(D$blended_growth, D$code, FUN = cumsum) + D$pop2025
D$pop_diff <- D$blended_pop - D$hybrid_pop

# Checks
say("\nCheck 5. SA4 and GCCSA totals equal Hybrid's in every FY (max absolute difference in people, over all SA4s / GCCSAs):")
for (y in FYS) { d <- D[D$fy == y, ]
  a <- max(abs(tapply(d$blended_pop, d$sa4, sum) - tapply(d$hybrid_pop, d$sa4, sum))); b <- max(abs(tapply(d$blended_pop, d$gccsa, sum) - tapply(d$hybrid_pop, d$gccsa, sum)))
  say("   FY", y, ": SA4 ", format(a, digits = 3), "; GCCSA ", format(b, digits = 3), "; national ", format(abs(sum(d$blended_pop) - sum(d$hybrid_pop)), digits = 3)); stopifnot(a < 1e-6, b < 1e-6) }
say("Blended share sums to 1 within each blended SA4-year: ", all(abs(tapply(D$blended_share[D$rule == "blended"], paste(D$sa4, D$fy)[D$rule == "blended"], sum) - 1) < 1e-9))
say("Negative blended populations: ", sum(D$blended_pop < 0), "; LGAs whose blended growth differs from Hybrid in FY26-30 total: ", sum(abs(tapply(D$blended_growth - D$hybrid_growth, D$code, sum)) > 1))
rl <- table(D$rule[D$fy == 2026]); say("Rules applied (LGA count, FY26): ", paste(names(rl), rl, sep = " = ", collapse = "; "))
sg <- D[D$fy == 2026 & D$rule != "blended" & D$part, ]; if (nrow(sg)) say("   SA4s kept at Hybrid in FY26: ", paste(sort(unique(sg$sa4)), collapse = "; "))
say("   Blended SA4-years where Hybrid's share has an LGA outside -25%..125% of the SA4 (unstable Hybrid shares): ", length(unique(paste(D$sa4, D$fy)[D$hybrid_share_extreme])))

o <- D[, c("code", "lga", "state", "sa4", "gccsa", "fy", "part", "rule", "pop_start", "hybrid_pop", "hybrid_growth", "hybrid_share", "completions", "housing_share",
           "blended_share", "blended_growth", "blended_pop", "pop_diff", "pct_sa4_on_assumption", "hybrid_share_extreme")]
names(o) <- c("lga_code", "lga", "state", "sa4", "gccsa", "fy_ending_june", "in_blend", "rule", "hybrid_pop_start", "hybrid_pop", "hybrid_growth", "hybrid_share_of_sa4_growth",
              "expected_completions", "housing_share_of_sa4", "blended_share_of_sa4_growth", "blended_growth", "implied_pop", "implied_minus_hybrid_pop",
              "pct_sa4_completions_on_flat_assumption", "hybrid_share_unstable")
o[sapply(o, is.numeric)] <- lapply(o[sapply(o, is.numeric)], function(v) round(v, 5))
write.csv(o, paste0(OUT, "forecast_shares_lga.csv"), row.names = FALSE)

# ---- Top 20 movers (FY30 population against Hybrid) ----------------------------------------------------------
t30 <- D[D$fy == 2030, ]; t30$pct <- 100 * t30$pop_diff / t30$hybrid_pop
t30$cum_h <- t30$hybrid_pop - t30$pop2025; t30$cum_b <- t30$blended_pop - t30$pop2025
top <- t30[order(-abs(t30$pop_diff)), ][1:20, ]
tt <- data.frame(LGA = top$lga, state = top$state, SA4 = top$sa4, hybrid_growth_FY26_30 = round(top$cum_h), blended_growth_FY26_30 = round(top$cum_b), change = round(top$pop_diff), pct_of_FY30_pop = round(top$pct, 1))
cat("\nTop 20 movers (end-FY30 population, blended minus Hybrid):\n"); print(tt, row.names = FALSE)
cat("\nSummary: total absolute reallocation (people moved, end FY30): ", round(sum(abs(t30$pop_diff)) / 2), "; LGAs moving more than 1% of FY30 pop: ", sum(abs(t30$pct) > 1), "\n")
# by SA4: where assumption dominates
pa <- aggregate(pct_sa4_completions_on_flat_assumption ~ fy_ending_june, o[o$in_blend, ], mean); say("\nMean (across SA4-LGA rows) share of completions on the flat assumption, by FY: ", paste(pa$fy_ending_june, round(pa$pct_sa4_completions_on_flat_assumption), sep = ":", collapse = "  "))
writeLines(chk, paste0(OUT, "forecast_shares_checks.txt"))
saveRDS(list(top = tt, nat = nat, D = D), paste0(OUT, "forecast_cache.rds"))
cat("Done.\n")

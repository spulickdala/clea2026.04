# =============================================================================
# Phase 2: backtest. Does the housing pipeline predict where growth goes within an SA4?
# =============================================================================
# Run from the project folder, after test/housing_pipeline.R:  Rscript test/housing_backtest.R
#
# Target: each LGA's share of its SA4's ERP growth, June 2021 -> June 2025 (and 2021-23, 2023-25).
# Predictors (each gives every LGA a share of its SA4; shares sum to 1 within each SA4):
#   A momentum   share of SA4 ERP growth 2016-21
#   B size       share of SA4 ERP, June 2021
#   C pipeline   expected completions FY22-FY25 from approvals up to June 2021 only, plus a flat assumption
#                for later approvals (each LGA x type's average monthly approvals over the 12 months to June 2021).
#                ABS lag and abandonment parameters are held at their FY2021 values (the latest year known in mid-2021).
#   D hindsight  expected completions FY22-FY25 from all actual approvals, with each year's own parameters
#   E blends     (1 - a) * A + a * C,  a = 0, 0.25, 0.5, 0.75, 1
# Added diagnostics (not in the hand-off; flagged in the summary):
#   A2           robust momentum: negative LGA growth floored at 0, and if the group's 2016-21 growth was below
#                MOM_MIN_PCT of its 2016 population the group falls back to size (B). Fixes A's blow-ups where the denominator is near 0.
#   E2_a         blends of A2 and C
#   Cpipe        completions FY22-25 from approvals observed up to June 2021 only (no flat assumption)
#   G            share of the group's approvals in the 12 months to June 2021 (all types; no lags or abandonment)
#
# ASSUMPTIONS beyond those in housing_pipeline.R
#   B1. LGAs with ERP >= MIN_POP at June 2021 are included; SA4 (or GCCSA) groups with one such LGA are dropped.
#       Shares are computed within the included LGAs only.
#   B2. A group-period whose total actual growth is <= MIN_GROWTH (people) is dropped, because "share of growth"
#       is undefined or explodes when the denominator is about zero or negative. MIN_GROWTH is a parameter.
#   B3. If a group's 2016-21 growth is <= 0 (A undefined) or its completions are zero (C, D undefined), that
#       predictor falls back to size share (B) for that group, and the count of fallbacks is reported.
#   B4. Weights in all summaries = LGA ERP at June 2021.

options(width = 200, stringsAsFactors = FALSE)
OUT <- "test/outputs/"
MIN_POP <- 5000; MIN_GROWTH <- 500; MIN_N <- 2; MOM_MIN_PCT <- 1
ALPHAS <- c(0, 0.25, 0.5, 0.75, 1)
cache <- readRDS(paste0(OUT, "pipeline_cache.rds"))
mon <- cache$mon; par <- cache$par; SPREAD <- cache$SPREAD
h <- readRDS("test/housing_test.rds")$lgas
chk <- character(); say <- function(...) { s <- paste0(...); cat(s, "\n"); chk <<- c(chk, s) }

# ---- pipeline functions (same as housing_pipeline.R) ---------------------------------
tri <- function(spread) { k <- -spread:spread; w <- (spread + 1) - abs(k); w / sum(w) }
qidx <- function(q) as.integer(substr(q, 1, 4)) * 4L + as.integer(substr(q, 6, 6)) - 1L
idx2q <- function(i) paste0(i %/% 4L, "Q", i %% 4L + 1L)
fy_of_q <- function(q) as.integer(substr(q, 1, 4)) + (as.integer(substr(q, 6, 6)) >= 3)
qtr_of_month <- function(m) paste0(substr(m, 1, 4), "Q", (as.integer(substr(m, 6, 7)) - 1) %/% 3 + 1)
# a: lga, state, type, qtr, fy (fy of approval, used for params), dwl. 'fixed_fy' forces the parameter year.
completions <- function(a, fixed_fy = NULL) {
  a$q <- qidx(a$qtr); pfy <- if (is.null(fixed_fy)) a$fy else rep(fixed_fy, nrow(a))
  p <- par[match(paste(a$state, a$type, pfy), paste(par$state, par$type, par$fy_approval)), ]
  keep <- 1 - p$abandon_pct / 100; lag <- round(p$total_lag_q); w <- tri(SPREAD); ks <- -SPREAD:SPREAD
  do.call(rbind, lapply(seq_along(ks), function(i) data.frame(lga = a$lga, type = a$type,
    comp_q = pmax(a$q + lag + ks[i], a$q), comp = a$dwl * keep * w[i])))
}
fy_sum <- function(r, fys) { r$fy <- fy_of_q(idx2q(r$comp_q)); r <- r[r$fy %in% fys, ]
  aggregate(comp ~ lga + type, r, sum) }

mon$qtr <- qtr_of_month(mon$month)
mon$fy <- fy_of_q(mon$qtr)
qa <- aggregate(dwl ~ lga + state + type + qtr + fy, mon, sum)
lga_state <- unique(mon[, c("lga", "state")])

# ---- Predictor C: approvals to June 2021 + flat assumption --------------------------------
known <- qa[qa$qtr <= "2021Q2", ]
last12 <- mon[mon$month >= "2020-07" & mon$month <= "2021-06", ]
avg_m <- aggregate(dwl ~ lga + state + type, last12, sum); avg_m$dwl <- avg_m$dwl / 12
fut_q <- idx2q(qidx("2021Q3"):qidx("2025Q2"))
fut <- merge(avg_m, data.frame(qtr = fut_q), by = NULL); fut$dwl <- fut$dwl * 3; fut$fy <- fy_of_q(fut$qtr)
cC <- completions(rbind(known, fut[, names(known)]), fixed_fy = 2021)
cD <- completions(qa)
cC_known <- completions(known, fixed_fy = 2021)

comp_set <- function(cc, fys) fy_sum(cc, fys)
periods <- list("2021-25" = 2022:2025, "2021-23" = 2022:2023, "2023-25" = 2024:2025, "2021-22" = 2022)
end_year <- list("2021-25" = c(2021, 2025), "2021-23" = c(2021, 2023), "2023-25" = c(2023, 2025), "2021-22" = c(2021, 2022))

say("PIPELINE FOR THE BACKTEST")
tot <- function(cc, fys) sum(comp_set(cc, fys)$comp)
say("Expected completions FY22-FY25: C (approvals to Jun 2021 + flat assumption) = ", round(tot(cC, 2022:2025)), "; of which from observed pre-Jul-2021 approvals = ", round(tot(cC_known, 2022:2025)),
    " (", round(100 * tot(cC_known, 2022:2025) / tot(cC, 2022:2025)), "%); D (all actual approvals) = ", round(tot(cD, 2022:2025)))
for (y in 2022:2025) say("   FY", y, ": share of C completions resting on the flat assumption = ", round(100 * (1 - tot(cC_known, y) / tot(cC, y))), "%")

# ---- LGA table ------------------------------------------------------------------------------
L <- data.frame(code = h$code, lga = h$lga, state = h$state, sa4 = h$sa4, gccsa = h$gccsa, capital = h$capital, approx = h$approx,
                pop21 = h$erp2021, stringsAsFactors = FALSE)
for (y in c(2016, 2021, 2022, 2023, 2025)) L[[paste0("erp", y)]] <- h[[paste0("erp", y)]]
say("\nLGAs in model list: ", nrow(L), "; with ERP >= ", MIN_POP, " at June 2021: ", sum(L$pop21 >= MIN_POP, na.rm = TRUE),
    " (small LGAs dropped: ", sum(L$pop21 < MIN_POP, na.rm = TRUE), ")")
appr12 <- tapply(last12$dwl, last12$lga, sum); L$appr12 <- as.numeric(appr12[L$code]); L$appr12[is.na(L$appr12)] <- 0
L <- L[!is.na(L$pop21) & L$pop21 >= MIN_POP & !is.na(L$sa4), ]

getc <- function(cc, fys, tp = NULL) { x <- comp_set(cc, fys); if (!is.null(tp)) x <- x[x$type %in% tp, ]
  v <- tapply(x$comp, x$lga, sum); out <- v[L$code]; out[is.na(out)] <- 0; as.numeric(out) }

run <- function(group, per, extra_types = FALSE) {
  d <- L; d$grp <- d[[group]]
  e <- end_year[[per]]; fys <- periods[[per]]
  d$growth <- d[[paste0("erp", e[2])]] - d[[paste0("erp", e[1])]]
  d$mom_g <- d$erp2021 - d$erp2016
  d$cC <- getc(cC, fys); d$cD <- getc(cD, fys); d$cCpipe <- getc(cC_known, fys); d$cG <- d$appr12
  if (extra_types) { d$cD_house <- getc(cD, fys, c("House", "Townhouse")); d$cD_apt <- getc(cD, fys, "Apartment")
                     d$cC_house <- getc(cC, fys, c("House", "Townhouse")); d$cC_apt <- getc(cC, fys, "Apartment") }
  n <- table(d$grp); d <- d[d$grp %in% names(n)[n >= MIN_N], ]
  gg <- tapply(d$growth, d$grp, sum); bad <- names(gg)[gg <= MIN_GROWTH]
  info <- list(n_groups_start = length(unique(d$grp)), dropped_growth = bad)
  d <- d[!d$grp %in% bad, ]
  sh <- function(v, g) v / ave(v, g, FUN = sum)
  d$actual <- sh(d$growth, d$grp)
  d$B <- sh(d$pop21, d$grp)
  mg <- ave(d$mom_g, d$grp, FUN = sum)
  d$A <- ifelse(mg > 0, d$mom_g / mg, d$B); info$A_fallback <- length(unique(d$grp[mg <= 0]))
  for (nm in c("C", "D", "Cpipe", "G", if (extra_types) c("D_house", "D_apt", "C_house", "C_apt"))) {
    v <- d[[paste0("c", nm)]]; s <- ave(v, d$grp, FUN = sum)
    d[[nm]] <- ifelse(s > 0, v / s, d$B); info[[paste0(nm, "_fallback")]] <- length(unique(d$grp[s <= 0])) }
  mp <- pmax(d$mom_g, 0); ms <- ave(mp, d$grp, FUN = sum); mpop <- ave(d$erp2016, d$grp, FUN = sum)
  weak <- (mg / mpop * 100 < MOM_MIN_PCT) | ms <= 0
  d$A2 <- ifelse(weak, d$B, mp / ms); info$A2_fallback <- length(unique(d$grp[weak]))
  for (a in ALPHAS) { d[[paste0("E_", a)]] <- (1 - a) * d$A + a * d$C; d[[paste0("E2_", a)]] <- (1 - a) * d$A2 + a * d$C }
  d$group <- group; d$period <- per
  list(d = d, info = info)
}
wcor <- function(x, y, w) { mx <- sum(w * x) / sum(w); my <- sum(w * y) / sum(w)
  sum(w * (x - mx) * (y - my)) / sqrt(sum(w * (x - mx)^2) * sum(w * (y - my)^2)) }

preds <- c("A", "A2", "B", "C", "D", "Cpipe", "G", paste0("E_", ALPHAS), paste0("E2_", ALPHAS))
score <- function(d, preds) {
  do.call(rbind, lapply(preds, function(p) {
    e <- abs(d[[p]] - d$actual) * 100
    data.frame(predictor = p, n_lga = nrow(d), n_groups = length(unique(d$grp)),
               wMAE_pp = sum(d$pop21 * e) / sum(d$pop21), MAE_pp = mean(e), wcor = wcor(d[[p]], d$actual, d$pop21),
               pct_beats_A = if (p == "A") NA else 100 * mean(abs(d[[p]] - d$actual) < abs(d$A - d$actual)),
               pct_C_beats_A = 100 * mean(abs(d$C - d$actual) < abs(d$A - d$actual)),
               pct_C_beats_A2 = 100 * mean(abs(d$C - d$actual) < abs(d$A2 - d$actual)))
  }))
}

# ---- Run ----------------------------------------------------------------------------------------
res <- list(); scores <- NULL
for (g in c("sa4", "gccsa")) for (per in names(periods)) {
  r <- run(g, per, extra_types = TRUE); d <- r$d; res[[paste(g, per)]] <- d
  say("\n[", g, ", ", per, "] groups after rules: ", length(unique(d$grp)), "; LGAs: ", nrow(d),
      "; groups dropped for total growth <= ", MIN_GROWTH, ": ", length(r$info$dropped_growth),
      if (length(r$info$dropped_growth)) paste0(" (", paste(r$info$dropped_growth, collapse = "; "), ")") else "",
      "; fallbacks to size: A in ", r$info$A_fallback, ", A2 in ", r$info$A2_fallback, " groups, C in ", r$info$C_fallback, ", D in ", r$info$D_fallback)
  # check 4: shares sum to 1
  for (p in c("actual", preds, "D_house", "D_apt", "C_house", "C_apt")) {
    ss <- tapply(d[[p]], d$grp, sum); stopifnot(all(abs(ss - 1) < 1e-9)) }
  say("   Check 4: actual and all predictor shares sum to 1 in every group: TRUE")
  allp <- c(preds, "D_house", "D_apt", "C_house", "C_apt")
  segs <- list(All = rep(TRUE, nrow(d)), "Capital city" = d$capital == "Capital city", "Rest of state" = d$capital == "Rest of state")
  for (sg in names(segs)) { dd <- d[segs[[sg]], ]; if (nrow(dd) < 3) next
    # extra types scored as plain predictors
    dd$D_house <- dd$D_house; s <- score(dd, allp); s$grouping <- g; s$period <- per; s$segment <- sg; scores <- rbind(scores, s) }
}
scores <- scores[, c("grouping", "period", "segment", "predictor", "n_lga", "n_groups", "wMAE_pp", "MAE_pp", "wcor", "pct_beats_A", "pct_C_beats_A", "pct_C_beats_A2")]
for (k in c("wMAE_pp", "MAE_pp", "wcor", "pct_beats_A", "pct_C_beats_A", "pct_C_beats_A2")) scores[[k]] <- round(scores[[k]], 3)
write.csv(scores, paste0(OUT, "backtest_scores.csv"), row.names = FALSE)

lga_out <- do.call(rbind, lapply(names(res), function(k) { d <- res[[k]]
  d[, c("group", "period", "grp", "code", "lga", "state", "capital", "approx", "pop21", "growth", "actual", "A", "A2", "B", "C", "D", "Cpipe", "G", paste0("E_", ALPHAS), paste0("E2_", ALPHAS), "D_house", "D_apt", "C_house", "C_apt")] }))
names(lga_out)[names(lga_out) == "grp"] <- "group_name"; names(lga_out)[names(lga_out) == "group"] <- "grouping"
lga_out[sapply(lga_out, is.numeric)] <- lapply(lga_out[sapply(lga_out, is.numeric)], function(x) round(x, 5))
write.csv(lga_out, paste0(OUT, "backtest_lga.csv"), row.names = FALSE)

# ---- Print headline tables ----------------------------------------------------------------------------
pr <- function(g, per, sg = "All", ps = c("A", "A2", "B", "C", "D", "Cpipe", "G", paste0("E_", ALPHAS), paste0("E2_", ALPHAS))) {
  x <- scores[scores$grouping == g & scores$period == per & scores$segment == sg & scores$predictor %in% ps, c("predictor", "n_lga", "n_groups", "wMAE_pp", "wcor", "pct_beats_A")]
  print(x, row.names = FALSE) }
for (per in names(periods)) { cat("\n== SA4,", per, "(All) ==\n"); pr("sa4", per) }
for (sg in c("Capital city", "Rest of state")) { cat("\n== SA4, 2021-25,", sg, "==\n"); pr("sa4", "2021-25", sg) }
cat("\n== GCCSA, 2021-25 ==\n"); pr("gccsa", "2021-25")
cat("\n== Type sensitivity (SA4, 2021-25): houses+townhouses only vs apartments only ==\n"); pr("sa4", "2021-25", "All", c("A", "C", "C_house", "C_apt", "D", "D_house", "D_apt"))

# best alpha
cat("\nBest alpha (lowest wMAE / highest wcor), SA4:\n")
for (fam in c("E_", "E2_")) for (per in names(periods)) for (sg in c("All", "Capital city", "Rest of state")) {
  x <- scores[scores$grouping == "sa4" & scores$period == per & scores$segment == sg & startsWith(scores$predictor, fam), ]
  cat(sprintf("  %-4s %s %-14s best alpha by wMAE = %s ; by wcor = %s\n", fam, per, sg, sub(fam, "", x$predictor[which.min(x$wMAE_pp)]), sub(fam, "", x$predictor[which.max(x$wcor)]))) }

# robustness: bootstrap over SA4s for wMAE difference C - A and for the best alpha (2021-25)
set.seed(1); d <- res[["sa4 2021-25"]]; gs <- unique(d$grp); B <- 1000
bs <- t(sapply(1:B, function(i) { gg <- sample(gs, replace = TRUE); dd <- do.call(rbind, lapply(seq_along(gg), function(j) { x <- d[d$grp == gg[j], ]; x$grp <- j; x }))
  m <- sapply(c("A", "A2", "C", paste0("E_", ALPHAS), paste0("E2_", ALPHAS)), function(p) sum(dd$pop21 * abs(dd[[p]] - dd$actual)) / sum(dd$pop21) * 100); m }))
diff <- bs[, "C"] - bs[, "A"]
say("\nBootstrap over SA4s (2021-25, ", B, " draws): wMAE(C) - wMAE(A) = ", round(mean(diff), 2), " pp, 90% interval [", round(quantile(diff, .05), 2), ", ", round(quantile(diff, .95), 2), "]; C beats A in ", round(100 * mean(diff < 0)), "% of draws")
diff2 <- bs[, "C"] - bs[, "A2"]
say("Bootstrap vs robust momentum A2: wMAE(C) - wMAE(A2) = ", round(mean(diff2), 2), " pp, 90% interval [", round(quantile(diff2, .05), 2), ", ", round(quantile(diff2, .95), 2), "]; C beats A2 in ", round(100 * mean(diff2 < 0)), "% of draws")
ba2 <- apply(bs[, paste0("E2_", ALPHAS)], 1, function(r) ALPHAS[which.min(r)])
say("Bootstrap best alpha for blends with A2: ", paste(names(table(ba2)), table(ba2), sep = ":", collapse = "  "))
ba <- apply(bs[, paste0("E_", ALPHAS)], 1, function(r) ALPHAS[which.min(r)])
say("Bootstrap best alpha (lowest wMAE): ", paste(names(table(ba)), table(ba), sep = ":", collapse = "  "))
d0 <- bs[, "E2_0.5"] - bs[, "A2"]; say("wMAE(alpha=0.5, A2 blend) - wMAE(A2): mean ", round(mean(d0), 2), " pp, 90% interval [", round(quantile(d0, .05), 2), ", ", round(quantile(d0, .95), 2), "]")

# also: SA4-level look at biggest misses and share of growth in dropped / tiny groups
cat("\nRun log saved. Done.\n")
saveRDS(list(scores = scores, res = res, chk = chk), paste0(OUT, "backtest_cache.rds"))
writeLines(chk, paste0(OUT, "backtest_checks.txt"))

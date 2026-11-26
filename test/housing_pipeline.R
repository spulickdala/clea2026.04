# =============================================================================
# Phase 1: housing pipeline. ABS building approvals -> expected dwelling completions by LGA
# =============================================================================
# Run from the project folder:  Rscript test/housing_pipeline.R
#
# Inputs
#   data/dwellings/lga_YYZZ_formatted.csv         ABS Building Approvals by LGA, monthly, Jul 2018 - Jun 2026
#   data/dwellings/Building Activity *.xlsx       ABS abandonment rates, commencement and completion times
#   data/raw/LGA_RegionalPopulation_2025_1.xlsx   2025 LGA codes (and ERP)
#   test/housing_test.rds                         ABS dwelling stock by LGA, June 2016-2022 (for validation)
# Outputs (test/outputs/)
#   pipeline_completions_lga.csv, pipeline_parameters.csv, pipeline_checks.txt
#   pipeline_cache.rds   (monthly approvals + parameters, reused by housing_backtest.R)
#
# ASSUMPTIONS (all of them; see also pipeline_parameters.csv)
#  A1. Only new dwellings (type_work 1), total sectors (own_sector 9). Detailed building types only.
#  A2. Completion share = 1 - abandonment rate for the FY of approval (latest FY if later). ABS gives
#      the state rate for all building types together (NSW, VIC, QLD, SA, WA only) and the national
#      rate by type (houses; other residential). We use the state rate for those five states (all types),
#      and the national rate by type for TAS, NT, ACT. Townhouses and apartments both use "other residential".
#  A3. Total lag (quarters) = average approval-to-commencement + average commencement-to-completion
#      for the FY of approval (latest FY if later). State value where the ABS publishes one; otherwise
#      the national ("Australia") value. Apartment lags exist only for NSW, VIC, QLD (others national).
#  A4. Completions are spread symmetrically (triangular weights) +/- SPREAD quarters around the
#      rounded mean lag. ABS gives averages, not distributions, so this is an assumption.
#  A5. Quarterly timing; approval quarter q -> completions in q + lag + k, k in [-SPREAD, SPREAD].
#      Weights that fall before the approval quarter are moved to the approval quarter (no negative lags).
# =============================================================================

suppressMessages(library(readxl))
options(width = 200, stringsAsFactors = FALSE)
SPREAD <- 2L                      # triangular half-width, quarters (parameter A4)
dir.create("test/outputs", showWarnings = FALSE)
OUT <- "test/outputs/"
chk <- character(); say <- function(...) { s <- paste0(...); cat(s, "\n"); chk <<- c(chk, s) }

# ---- 1. Approvals -----------------------------------------------------------------------
fs <- list.files("data/dwellings", pattern = "^lga_[0-9]{4}_formatted\\.csv$", full.names = TRUE)
raw <- do.call(rbind, lapply(fs, function(f) {
  d <- read.csv(f, stringsAsFactors = FALSE, colClasses = "character"); names(d) <- tolower(names(d))
  d <- d[, c("app_month", "own_sector", "type_work", "type_bld", "lga_code", "dwl")]
  d$file <- basename(f); d }))
blank <- is.na(raw$app_month) | raw$app_month == "" | is.na(raw$lga_code) | raw$lga_code == ""
say("Blank rows dropped: ", sum(blank), " (of ", nrow(raw), ")")
raw <- raw[!blank, ]
raw$dwl_num <- suppressWarnings(as.numeric(raw$dwl))
say("Rows with 'np' (not published) dwellings in type_work 1, own_sector 9: ",
    sum(raw$dwl == "np" & raw$type_work == "1" & raw$own_sector == "9"))
for (k in c("own_sector", "type_work", "type_bld")) raw[[k]] <- as.integer(raw[[k]])

# Check A: new-work, total sector, detailed codes sum to the totals (LGA level, all LGAs)
nw <- raw[raw$own_sector == 9 & raw$type_work == 1, ]
nw$dwl_num[is.na(nw$dwl_num)] <- 0
tt <- tapply(nw$dwl_num, list(nw$type_bld), sum)
say("Check 1a. Sum over all rows (LGAs + state + Australia rows, so 3x the true total) by type_bld, new work, total sectors:")
say("   ", paste(names(tt)[names(tt) %in% c("100","110","120","121","122","130","131","132","133","134","150")],
                 round(tt[names(tt) %in% c("100","110","120","121","122","130","131","132","133","134","150")]), collapse = "; "))
w <- reshape(nw[nw$type_bld %in% c(110,121,122,131,132,133,134,120,130,100), c("app_month","lga_code","type_bld","dwl_num")],
             idvar = c("app_month","lga_code"), timevar = "type_bld", direction = "wide")
w[is.na(w)] <- 0
d1 <- w$dwl_num.120 - (w$dwl_num.121 + w$dwl_num.122)
d2 <- w$dwl_num.130 - (w$dwl_num.131 + w$dwl_num.132 + w$dwl_num.133 + w$dwl_num.134)
d3 <- w$dwl_num.100 - (w$dwl_num.110 + w$dwl_num.120 + w$dwl_num.130)
say("Check 1b. Rows where 121+122 != 120: ", sum(d1 != 0), "; 131..134 != 130: ", sum(d2 != 0), "; 110+120+130 != 100: ", sum(d3 != 0),
    " (of ", nrow(w), " LGA-months)")
# sectors: 1 + 5 = 9?
sc <- raw[raw$type_work == 1 & raw$type_bld == 100 & raw$lga_code == "0", ]
sc$v <- suppressWarnings(as.numeric(sc$dwl)); s <- tapply(sc$v, list(sc$app_month, sc$own_sector), sum)
say("Check 1c. Sectors: months where private(1) + public(5) != total(9) (national, all new dwellings): ",
    sum(s[, "1"] + s[, "5"] != s[, "9"]), " of ", nrow(s))

# other work types (excluded): report dwellings
ow <- raw[raw$own_sector == 9 & raw$type_bld == 100 & raw$type_work %in% c(1, 2, 7, 8) & raw$lga_code == "0", ]
ow$v <- as.numeric(ow$dwl); ow$fy <- substr(ow$file, 5, 8)
x <- tapply(ow$v, list(ow$fy, c("1"="new","2"="alterations","7"="conversions","8"="alt+conv")[as.character(ow$type_work)]), sum)
say("Dwellings by type of work, national, total sectors (only 'new' is used):"); say(paste(capture.output(print(x)), collapse = "\n"))
say("  Other work types as % of new, whole period: ", round(100 * sum(x[, c("alterations","conversions","alt+conv")], na.rm = TRUE) / sum(x[, "new"]), 2), "%")

# ---- 2. LGA codes -> 2025 ------------------------------------------------------------------
rp <- as.data.frame(read_excel("data/raw/LGA_RegionalPopulation_2025_1.xlsx", .name_repair = "minimal"), check.names = FALSE)
rp <- rp[!is.na(rp[["Local Government Areas 2025 code"]]), ]
lga25 <- data.frame(code = as.character(rp[["Local Government Areas 2025 code"]]), name = rp[["Local Government Areas 2025 name"]],
                    state = rp[["State name 2021"]])
# 2021 -> 2025 code changes (LGA_Correspondence.xlsx, right-hand table). All other 2021 codes are unchanged.
recode <- c("25250" = "24700",   # Moreland -> Merri-bek
            "71300" = "71500")   # East Arnhem recoded
state_of <- c("1"="New South Wales","2"="Victoria","3"="Queensland","4"="South Australia","5"="Western Australia",
              "6"="Tasmania","7"="Northern Territory","8"="Australian Capital Territory","9"="Other Territories")
abbr <- c("New South Wales"="NSW","Victoria"="VIC","Queensland"="QLD","South Australia"="SA","Western Australia"="WA",
          "Tasmania"="TAS","Northern Territory"="NT","Australian Capital Territory"="ACT","Other Territories"="OT")

# keep real LGA codes: 5 digits. 0 = Australia, 1-9 = states/territories (kept aside for validation)
agg <- nw[nw$type_bld %in% c(100), ]
state_tot <- agg[nchar(agg$lga_code) == 1, c("app_month", "lga_code", "dwl_num")]
aus_tot <- agg[agg$lga_code == "0", c("app_month", "dwl_num")]
nat_h <- nw[nw$lga_code == "0" & nw$type_bld == 110, ]; nat_h$fy <- substr(nat_h$file, 5, 8)
say("Check 1d. National new houses per month (lga_code 0, type 110), 2024-25: min ",
    min(nat_h$dwl_num[nat_h$fy == "2425"]), ", max ", max(nat_h$dwl_num[nat_h$fy == "2425"]), " (ABS: about 9,000-10,000)")
nw <- nw[nchar(nw$lga_code) == 5 & nw$type_bld %in% c(110, 121, 122, 131, 132, 133, 134), ]
nw$type <- ifelse(nw$type_bld == 110, "House", ifelse(nw$type_bld %in% c(121, 122), "Townhouse", "Apartment"))
nw$code25 <- ifelse(nw$lga_code %in% names(recode), recode[nw$lga_code], nw$lga_code)
nw$fy_file <- substr(nw$file, 5, 8)
# state totals vs sum of LGAs (before mapping)
ls <- tapply(nw$dwl_num, list(substr(nw$lga_code, 1, 1)), sum)
st_all <- agg[nchar(agg$lga_code) == 1 & agg$lga_code != "0", ]; ss <- tapply(st_all$dwl_num, st_all$lga_code, sum)
say("Check 1e. Dwellings 2018-19 to 2025-26: ABS state rows vs sum of detailed LGA rows (new work, total sectors)")
cmp <- data.frame(state = abbr[state_of[names(ss)]], ABS_state_total = round(ss), sum_of_LGAs = round(ls[names(ss)]))
cmp$diff <- cmp$ABS_state_total - cmp$sum_of_LGAs; say(paste(capture.output(print(cmp, row.names = FALSE)), collapse = "\n"))
say("   Australia (code 0) total: ", round(sum(aus_tot$dwl_num)), "; sum of state rows: ", round(sum(ss)))

unm <- nw[!nw$code25 %in% lga25$code, ]
if (nrow(unm)) {
  u <- aggregate(dwl_num ~ lga_code + fy_file, unm, sum)
  say("Check 2. LGA codes in approvals NOT in the 2025 list (after the two explicit recodes), with dwellings (new, all types):")
  uw <- reshape(u, idvar = "lga_code", timevar = "fy_file", direction = "wide"); uw[is.na(uw)] <- 0
  uw$total <- rowSums(uw[, -1]); say(paste(capture.output(print(uw[order(-uw$total), ], row.names = FALSE)), collapse = "\n"))
  say("   Unmapped total: ", round(sum(unm$dwl_num)), " dwellings = ", round(100 * sum(unm$dwl_num) / sum(nw$dwl_num), 3), "% of all LGA approvals. Dropped.")
  say("   Codes ending 499/799 are 'no usual address' / 'migratory' (zero dwellings). 10130 and 14200 appear only in 2018-19/2019-20",
      " and are not in the 2021 correspondence: names could not be checked, so they are left unmapped.")
}
say("   Recoded: ", paste(names(recode), "->", recode, collapse = "; "), "; dwellings recoded: ",
    round(sum(nw$dwl_num[nw$lga_code %in% names(recode)])))
nw <- nw[nw$code25 %in% lga25$code, ]
nw$state <- abbr[lga25$state[match(nw$code25, lga25$code)]]
nw$qtr <- paste0(substr(nw$app_month, 1, 4), "Q", (as.integer(substr(nw$app_month, 6, 7)) - 1) %/% 3 + 1)
# monthly LGA x type (2025 codes)
mon <- aggregate(dwl_num ~ code25 + state + type + app_month, nw, sum); names(mon) <- c("lga", "state", "type", "month", "dwl")
say("Check 1f. Missing months/LGA-type cells are zero approvals (ABS lists every LGA x month). Months covered: ",
    min(mon$month), " to ", max(mon$month), " (", length(unique(mon$month)), ")")
say("Mapped LGAs: ", length(unique(mon$lga)), " of ", nrow(lga25), " in the 2025 list; approvals mapped: ", round(sum(mon$dwl)))

# ---- 3. ABS parameters -------------------------------------------------------------------------
rd <- function(f, s) { d <- as.data.frame(read_excel(file.path("data/dwellings", f), sheet = s, col_names = FALSE, col_types = "text", .name_repair = "minimal"))
  h <- which(d[[1]] == "Financial Year")[1]; r <- d[(h + 1):nrow(d), ]; r <- r[!is.na(r[[1]]) & grepl("^[0-9]{4}-[0-9]{4}$", r[[1]]), ]
  names(r) <- unlist(d[h, ]); r }
fyn <- function(x) as.integer(substr(x, 1, 4)) + 1L          # "2018-2019" -> 2019 (FY ending June)
long <- function(d, src, what, type) { d <- d[, !is.na(names(d))]; res <- NULL
  for (j in names(d)[-1]) res <- rbind(res, data.frame(fy = fyn(d[[1]]), region = j, value = as.numeric(d[[j]]), what = what, type = type, source = src))
  res }
f_ab <- "Building Activity Abandonment rates for new dwellings.xlsx"
f_cm <- "Building Activity Average dwelling commencement times.xlsx"
f_cp <- "Building Activity Average dwelling completion times.xlsx"
ab <- rd(f_ab, "Abandonment Rate")
say("ABS tables found: abandonment sheets = Abandoned Dwellings (counts by state, type, time in pipeline) and Abandonment Rate (%); ",
    "commencement and completion sheets = New Houses, New Townhouses, New Apartments. 17 rows each (FY2015-16 to FY2025-26); no further blocks.")
ab_state <- long(ab[, c("Financial Year", "NSW", "VIC", "QLD", "SA", "WA")], paste(f_ab, "Abandonment Rate"), "abandon_pct", "All")
ab_nat <- rbind(long(ab[, c("Financial Year", "New Houses")], paste(f_ab, "Abandonment Rate"), "abandon_pct", "House"),
                long(ab[, c("Financial Year", "New Other Residential")], paste(f_ab, "Abandonment Rate"), "abandon_pct", "Other residential"))
tm <- list()
for (k in list(c("House", "New Houses"), c("Townhouse", "New Townhouses"), c("Apartment", "New Apartments"))) {
  tm[[length(tm) + 1]] <- long(rd(f_cm, k[2]), paste(f_cm, k[2]), "commence_q", k[1])
  tm[[length(tm) + 1]] <- long(rd(f_cp, k[2]), paste(f_cp, k[2]), "complete_q", k[1]) }
tm <- do.call(rbind, tm); tm$region[tm$region == "Australia"] <- "AUS"
FYMAX <- max(tm$fy)
pick <- function(df, fy) { fy <- pmin(fy, max(df$fy)); df$value[match(fy, df$fy)] }

states <- c("NSW","VIC","QLD","SA","WA","TAS","NT","ACT","OT")   # OT = Jervis Bay, Christmas Is., Cocos: national fallbacks
types <- c("House","Townhouse","Apartment"); fys <- 2019:2026
par <- do.call(rbind, lapply(states, function(s) do.call(rbind, lapply(types, function(ty) do.call(rbind, lapply(fys, function(y) {
  # abandonment
  if (s %in% unique(ab_state$region)) { a <- ab_state[ab_state$region == s & ab_state$fy == y, ]; a_val <- a$value; a_src <- paste0("State rate, all types (", s, ")"); a_srcf <- a$source }
  else { ty2 <- ifelse(ty == "House", "House", "Other residential"); a <- ab_nat[ab_nat$type == ty2 & ab_nat$fy == y, ]; a_val <- a$value; a_src <- paste0("National rate, ", ty2, " (no state rate for ", s, ")"); a_srcf <- a$source }
  # lags
  g <- function(w) { d <- tm[tm$type == ty & tm$what == w, ]; v <- d[d$region == s & d$fy == y, ]
    if (nrow(v)) list(v = v$value, src = paste0(s, " value"), f = v$source) else { v <- d[d$region == "AUS" & d$fy == y, ]; list(v = v$value, src = paste0("National value (no ", s, " series)"), f = v$source) } }
  cm <- g("commence_q"); cp <- g("complete_q")
  data.frame(state = s, type = ty, fy_approval = y, abandon_pct = a_val, abandon_source = a_src,
             commence_q = cm$v, commence_source = cm$src, complete_q = cp$v, complete_source = cp$src,
             total_lag_q = cm$v + cp$v, source_files = paste(unique(c(a_srcf, cm$f, cp$f)), collapse = " | "))
})))))); rownames(par) <- NULL
say("Parameters: FY of approval 2019-2026 (FY2026 = ABS year 2025-26, partial-year averages). 'Latest year' rule used for FY > ", FYMAX, ": none needed (ABS tables reach FY2026).")
say("  FY2026 values are for dwellings completed/abandoned so far in 2025-26 and are less stable than earlier years.")
write.csv(par, paste0(OUT, "pipeline_parameters.csv"), row.names = FALSE)

# ---- 4. Spread approvals into completions ---------------------------------------------------------
tri <- function(spread) { k <- -spread:spread; w <- (spread + 1) - abs(k); w / sum(w) }
qidx <- function(q) as.integer(substr(q, 1, 4)) * 4L + as.integer(substr(q, 6, 6)) - 1L   # integer quarter index
idx2q <- function(i) paste0(i %/% 4L, "Q", i %% 4L + 1L)
fy_of_q <- function(q) { y <- as.integer(substr(q, 1, 4)); qq <- as.integer(substr(q, 6, 6)); y + (qq >= 3) }   # FY ends June: Q3 (Jul-Sep), Q4 start next FY
# quarter label "YYYYQn": calendar quarters; Q1 = Jan-Mar, Q3 = Jul-Sep
mon$qtr <- paste0(substr(mon$month, 1, 4), "Q", (as.integer(substr(mon$month, 6, 7)) - 1) %/% 3 + 1)
mon$fy <- fy_of_q(mon$qtr)
qa <- aggregate(dwl ~ lga + state + type + qtr + fy, mon, sum)

# expand ONE approvals table (quarterly) into completions by quarter. 'a' needs: lga,state,type,qtr,fy,dwl
expand <- function(a, spread = SPREAD, horizon_q = qidx("2031Q2")) {
  a$q <- qidx(a$qtr)
  key <- paste(a$state, a$type, a$fy); pk <- paste(par$state, par$type, par$fy_approval)
  p <- par[match(key, pk), ]
  a$keep <- 1 - p$abandon_pct / 100; a$lag <- round(p$total_lag_q)
  w <- tri(spread); ks <- -spread:spread
  out <- vector("list", length(ks))
  for (i in seq_along(ks)) {
    tq <- pmax(a$q + a$lag + ks[i], a$q)                 # A5: not before approval quarter
    out[[i]] <- data.frame(lga = a$lga, type = a$type, state = a$state, appr_qtr_idx = a$q, comp_q = tq, comp = a$dwl * a$keep * w[i], aband = a$dwl * (1 - a$keep) * w[i])
  }
  r <- do.call(rbind, out); r }

# conservation: completions inside horizon + beyond horizon + abandoned = approvals
r <- expand(qa)
r$qtr <- idx2q(r$comp_q); r$fy <- fy_of_q(r$qtr)
inwin <- r$comp_q <= qidx("2026Q2")
tot_appr <- sum(qa$dwl)
comp_in <- sum(r$comp[inwin]); comp_pipe <- sum(r$comp[!inwin]); aband <- sum(r$aband)
say("Check 3. Conservation (approvals Jul 2018 - Jun 2026): approvals ", round(tot_appr), " = completed to Jun 2026 ", round(comp_in),
    " + still in pipeline at Jun 2026 ", round(comp_pipe), " + abandoned ", round(aband), " = ", round(comp_in + comp_pipe + aband),
    "  (difference ", round(tot_appr - (comp_in + comp_pipe + aband), 6), ")")
stopifnot(abs(tot_appr - (comp_in + comp_pipe + aband)) < 1e-6)

# ---- 5. Outputs: LGA x type x FY -----------------------------------------------------------------
ca <- aggregate(comp ~ lga + type + fy, r[inwin, ], sum)
ap <- aggregate(dwl ~ lga + type + fy, qa, sum); names(ap)[4] <- "approvals"
grid <- expand.grid(lga = lga25$code, type = types, fy = 2019:2026, stringsAsFactors = FALSE)
out <- merge(merge(grid, ap, all.x = TRUE), ca, all.x = TRUE); out[is.na(out)] <- 0
names(out)[names(out) == "comp"] <- "expected_completions"
first_q <- qidx("2018Q3")
out$name <- lga25$name[match(out$lga, lga25$code)]; out$state <- abbr[lga25$state[match(out$lga, lga25$code)]]
# coverage by FY and type: share of the triangular completion window whose source approval quarter is on or after 2018Q3
# (reference lag = simple mean over states of the total lag for FY2019 approvals, by type)
covt <- sapply(types, function(ty) sapply(2019:2026, function(y) {
  qs <- (qidx(paste0(y - 1, "Q3"))):(qidx(paste0(y, "Q2")))
  lagq <- round(mean(par$total_lag_q[par$type == ty & par$fy_approval == 2019]))
  w <- tri(SPREAD); ks <- -SPREAD:SPREAD; tot <- 0; obs <- 0
  for (q in qs) for (i in seq_along(ks)) { src <- q - lagq - ks[i]; tot <- tot + w[i]; obs <- obs + w[i] * (src >= first_q) }
  obs / tot }))
rownames(covt) <- 2019:2026
covfy <- covt[, "House"]   # kept for the validation text below (houses); apartments see covt
say("Share of each FY's completions reachable from observed approvals (window starts Jul 2018), by type, using the FY2019 mean lag:")
say(paste(capture.output(print(round(100 * covt))), collapse = "\n"))
say("  Apartments take about 8-9 quarters from approval to completion, so FY2019-FY2021 completions from apartments are heavily understated;",
    " FY2022 onwards is largely complete for all types.")
out$name <- lga25$name[match(out$lga, lga25$code)]; out$state <- abbr[lga25$state[match(out$lga, lga25$code)]]
out$pct_from_observed_approvals <- round(100 * covt[cbind(as.character(out$fy), out$type)])
out <- out[, c("lga", "name", "state", "type", "fy", "approvals", "expected_completions", "pct_from_observed_approvals")]
out <- out[order(out$lga, out$type, out$fy), ]
names(out)[5] <- "fy_ending_june"
write.csv(transform(out, approvals = round(approvals, 2), expected_completions = round(expected_completions, 3)),
          paste0(OUT, "pipeline_completions_lga.csv"), row.names = FALSE)
say("Wrote pipeline_completions_lga.csv (", nrow(out), " rows) and pipeline_parameters.csv (", nrow(par), " rows)")

# ---- 6. Validation vs dwelling stock change ------------------------------------------------------------
h <- readRDS("test/housing_test.rds")$lgas
comp_fy <- aggregate(expected_completions ~ lga + fy_ending_june, out, sum)
val <- NULL
for (y in 2021:2022) {
  d <- data.frame(lga = h$code, name = h$lga, state = abbr[h$state], stock_change = h[[paste0("dw", y)]] - h[[paste0("dw", y - 1)]],
                  approx = h$approx, small = h$small, dw_prev = h[[paste0("dw", y - 1)]])
  d$comp <- comp_fy$expected_completions[match(paste(d$lga, y), paste(comp_fy$lga, comp_fy$fy_ending_june))]; d$comp[is.na(d$comp)] <- 0
  d$fy <- y; val <- rbind(val, d) }
say("\nVALIDATION against ABS estimated dwelling stock change (June to June), FY2021 and FY2022 only")
say("  (Approvals start Jul 2018: coverage of the completion window FY2021 = houses ", round(100 * covt["2021", "House"]), "%, townhouses ", round(100 * covt["2021", "Townhouse"]), "%, apartments ", round(100 * covt["2021", "Apartment"]), "%; FY2022 = ", round(100 * covt["2022", "House"]), "/", round(100 * covt["2022", "Townhouse"]), "/", round(100 * covt["2022", "Apartment"]), "%. FY2021 is therefore biased low, mainly for apartments.)")
v <- function(d) { data.frame(n_lga = nrow(d), stock_change = round(sum(d$stock_change)), exp_completions = round(sum(d$comp)),
        implied_demolition_pct_of_completions = round(100 * (1 - sum(d$stock_change) / sum(d$comp)), 1)) }
for (y in 2021:2022) {
  d <- val[val$fy == y, ]; say("FY", y, " national: ", paste(names(v(d)), unlist(v(d)), sep = "=", collapse = ", "))
  bs <- do.call(rbind, lapply(split(d, d$state), v)); say(paste(capture.output(print(bs)), collapse = "\n"))
  ok <- !d$approx & d$dw_prev > 0
  say("   LGA-level (excluding approx LGAs, n=", sum(ok), "): Pearson r = ", round(cor(d$stock_change[ok], d$comp[ok]), 3),
      "; Spearman = ", round(cor(d$stock_change[ok], d$comp[ok], method = "spearman"), 3),
      "; weighted mean abs error (weights = stock change) = ", round(sum(abs(d$stock_change[ok] - d$comp[ok])) / sum(d$stock_change[ok]) * 100, 1), "% of stock change",
      "; median abs error = ", round(median(abs(d$stock_change[ok] - d$comp[ok]))), " dwellings")
}
d <- aggregate(cbind(stock_change, comp) ~ lga + approx, val, sum); ok <- !d$approx
say("FY2021+FY2022 combined, LGA-level (n=", sum(ok), "): Pearson r = ", round(cor(d$stock_change[ok], d$comp[ok]), 3), "; Spearman = ", round(cor(d$stock_change[ok], d$comp[ok], method = "spearman"), 3))
say("Note: implied demolition % is stock change versus expected completions; a negative value means stock grew faster than expected completions",
    " (approvals pre-July 2018 missing in FY2021, ABS stock estimates are modelled, abandonment rates are averages).")

writeLines(chk, paste0(OUT, "pipeline_checks.txt"))
saveRDS(list(mon = mon, qa = qa, par = par, lga25 = lga25, SPREAD = SPREAD, covfy = covfy, covt = covt), paste0(OUT, "pipeline_cache.rds"))
cat("\nDone.\n")

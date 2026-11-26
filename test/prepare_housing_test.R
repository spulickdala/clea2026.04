# =============================================================================
# Housing supply vs migration, 2016-21: data preparation for the test dashboard
# =============================================================================
#
# Question: over 2016-21, did councils (LGAs) that added more dwellings also gain more
# people, and through which channel? Compared within SA4s (local labour markets) as well
# as within GCCSAs and nationally.
#
# Inputs (run from the project folder):
#   test/ASGS21_2016q2-2022q2.xlsx               ABS estimated dwelling stock by SA2 (2021 codes), quarterly 2016-22
#   data/shapefiles/SA2_2026_AUST_SHP_GDA2020/    SA2 boundaries (2026 edition)
#   data/shapefiles/LGA_2026_AUST_SHP_GDA2020/    LGA boundaries
#   data/raw/lga21x25_migration_5yr.xlsx          2021 Census: LGA 5 years ago (Aug 2016) x LGA now (Aug 2021)
#   data/raw/LGA_Correspondence.xlsx              2021 LGA names -> 2025 LGA names (Census origins)
#   data/raw/LGA_RegionalPopulation_2025_1.xlsx   ABS ERP by LGA, 2001-2025 (2025 boundaries)
#   model/20261103 ... v3.xlsx                    each LGA's SA4 and GCCSA, as used in the forecasts
#
# Dwellings to LGAs: each SA2 goes to the LGA holding at least 95% of its land, or is split
# across LGAs by land share. LGAs where more than a quarter of dwellings come from such
# splits are flagged as approximate.
# The dwelling data uses 2021 SA2 codes and the boundaries are 2026. Most codes are
# unchanged. SA2s that ABS split or renumbered for 2026 (often fast-growing areas) are
# matched to 2026 SA2s in the same SA4 whose names start the same way; failing that, to
# the main LGA of the SA3 (or SA4). The method used is recorded per SA2.
#
# Output: test/housing_test.rds

suppressMessages(library(sf)); sf_use_s2(FALSE)
xl <- function(path, sheet = NULL) as.matrix(readxl::read_excel(path, sheet = sheet, col_names = FALSE,
                                                                col_types = "text", .name_repair = "minimal"))
num <- function(x) suppressWarnings(as.numeric(x))
small_lga <- 5000  # LGAs below this 2016 population are flagged

# ---- LGAs: ERP, SA4 and GCCSA ---------------------------------------------------
rp <- as.data.frame(readxl::read_excel("data/raw/LGA_RegionalPopulation_2025_1.xlsx", .name_repair = "minimal"))
rp <- rp[!is.na(rp[["Local Government Areas 2025 code"]]), ]
lga <- data.frame(code = as.character(rp[["Local Government Areas 2025 code"]]), lga = rp[["Local Government Areas 2025 name"]],
                  state = rp[["State name 2021"]])
erp_years <- 2013:2025
for (y in erp_years) lga[[paste0("erp", y)]] <- num(rp[[paste("Estimated resident population", y)]])
# Fixed range so column A (empty) isn't skipped: B = LGA code, E = SA4, F = GCCSA
v3 <- as.matrix(readxl::read_excel("model/20261103 CLEA2026.04 - Muni Growth Benchmarks v3.xlsx", sheet = "3.1 Model",
                                   range = "A13:F560", col_names = FALSE, col_types = "text", .name_repair = "minimal"))
reg <- v3[, c(2, 5, 6)]  # LGA code, SA4, GCCSA as used in the model
stopifnot(sum(reg[, 1] %in% lga$code) > 540)
lga$sa4 <- reg[match(lga$code, reg[, 1]), 2]; lga$gccsa <- reg[match(lga$code, reg[, 1]), 3]
lga$capital <- ifelse(grepl("^Greater|Australian Capital", lga$gccsa), "Capital city", "Rest of state")

# ---- Dwelling stock by SA2, at each 30 June ---------------------------------------
st <- xl("test/ASGS21_2016q2-2022q2.xlsx", "Table 1")
dates <- as.Date(num(st[7, ]), origin = "1899-12-30")
june <- which(format(dates, "%m-%d") == "06-30")
rows <- which(grepl("^[0-9]{9}$", st[, 9]))
sa2 <- data.frame(sa2 = st[rows, 9], sa2_name = st[rows, 10], sa3 = st[rows, 7])
for (j in june) sa2[[paste0("dw", format(dates[j], "%Y"))]] <- num(st[rows, j])
stock_years <- as.integer(format(dates[june], "%Y"))
dw_cols <- paste0("dw", stock_years)

# ---- SA2 (2026) -> LGA land shares ---------------------------------------------------
s26 <- st_read("data/shapefiles/SA2_2026_AUST_SHP_GDA2020/SA2_2026_AUST_GDA2020.shp", quiet = TRUE)
s26 <- st_make_valid(st_transform(s26[!st_is_empty(s26), ], 3577))
l <- st_read("data/shapefiles/LGA_2026_AUST_SHP_GDA2020/LGA_2026_AUST_GDA2020.shp", quiet = TRUE)
l <- st_make_valid(st_transform(l[!st_is_empty(l), ], 3577))
ix <- suppressWarnings(st_intersection(s26[c("SA2_CODE26")], l[c("LGA_CODE26")]))
ix$a <- as.numeric(st_area(ix)); ix <- st_drop_geometry(ix)
ix$SA2_CODE26 <- as.character(ix$SA2_CODE26); ix$LGA_CODE26 <- as.character(ix$LGA_CODE26)
s26d <- st_drop_geometry(s26)

# Land shares of a set of 2026 SA2s across LGAs. Slivers under 1% are dropped. If one LGA
# holds at least `whole_share`, the SA2 goes to it whole; otherwise it is split by land share.
whole_share <- 0.95
lga_shares <- function(codes26) {
  a <- ix[ix$SA2_CODE26 %in% codes26, ]
  if (!nrow(a)) return(NULL)
  sh <- tapply(a$a, a$LGA_CODE26, sum); sh <- sh / sum(sh); sh <- sh[sh >= 0.01]; sh <- sh / sum(sh)
  if (max(sh) >= whole_share) sh <- setNames(1, names(sh)[which.max(sh)])
  sh
}

# ---- 2021 SA2s -> LGAs ------------------------------------------------------------
# Same code in 2026: use that SA2's land. Otherwise (split or renumbered for 2026): the 2026
# SA2s in the same SA4 (first 3 digits of the code) whose names start the same way and that
# have no 2021 match. Otherwise: the LGA holding most of the SA4's land in the same SA3 or SA4.
prefix <- function(x) sub(" - .*$", "", sub(" \\(.*$", "", x))
unused26 <- s26d[!s26d$SA2_CODE26 %in% sa2$sa2, ]
alloc <- list(); sa2$method <- NA
for (i in seq_len(nrow(sa2))) {
  code <- sa2$sa2[i]
  if (code %in% s26d$SA2_CODE26) { sh <- lga_shares(code); m <- "Same SA2 code in 2026" }
  else {
    cand <- unused26$SA2_CODE26[substr(unused26$SA2_CODE26, 1, 3) == substr(code, 1, 3) &
                                prefix(unused26$SA2_NAME26) == prefix(sa2$sa2_name[i])]
    if (length(cand)) { sh <- lga_shares(cand); m <- "Matched to 2026 SA2s by name" }
    else {
      same_sa3 <- s26d$SA2_CODE26[s26d$SA3_CODE26 == sa2$sa3[i]]
      pool <- if (length(same_sa3)) same_sa3 else s26d$SA2_CODE26[substr(s26d$SA2_CODE26, 1, 3) == substr(code, 1, 3)]
      sh <- lga_shares(pool); if (!is.null(sh)) sh <- setNames(1, names(sh)[which.max(sh)])
      m <- "Main LGA of its SA3/SA4 (no name match)"
    }
  }
  if (is.null(sh)) next
  sa2$method[i] <- if (length(sh) > 1) paste0(m, ", split by land") else m
  alloc[[length(alloc) + 1]] <- data.frame(sa2 = code, lga_code = names(sh), w = as.numeric(sh), split = length(sh) > 1)
}
alloc <- do.call(rbind, alloc)
cat("SA2 -> LGA assignment (share of 2021 dwellings):\n")
print(round(100 * tapply(sa2$dw2021, sa2$method, sum, na.rm = TRUE) / sum(sa2$dw2021, na.rm = TRUE), 2))
cat(sprintf("Dwellings left unassigned: %.3f%%\n", 100 * sum(sa2$dw2021[is.na(sa2$method)], na.rm = TRUE) / sum(sa2$dw2021, na.rm = TRUE)))

a <- merge(alloc, sa2, by = "sa2")
for (v in dw_cols) a[[v]] <- a[[v]] * a$w
dw_lga <- aggregate(a[dw_cols], by = list(code = a$lga_code), FUN = sum, na.rm = TRUE)
lga <- merge(lga, dw_lga, by = "code", all.x = TRUE)
# How each LGA's dwelling count was built (shares of its 2021 dwellings)
by_m <- function(cond) { x <- tapply(a$dw2021 * cond, a$lga_code, sum, na.rm = TRUE); as.numeric(x[lga$code]) / lga$dw2021 }
lga$dw_share_split <- by_m(a$split)
lga$dw_share_renamed <- by_m(!grepl("^Same SA2 code", a$method))
lga$dw_share_split[is.na(lga$dw_share_split)] <- 0; lga$dw_share_renamed[is.na(lga$dw_share_renamed)] <- 0
lga$approx <- lga$dw_share_split > 0.25   # more than a quarter of its dwellings come from SA2s split by land
sa2$lga <- NA  # (an SA2 can now go to several LGAs; see alloc)

# ---- Census 5-year moves, by LGA ---------------------------------------------------
mg <- xl("data/raw/lga21x25_migration_5yr.xlsx")
corr <- xl("data/raw/LGA_Correspondence.xlsx")
# Columns 1-2 are 2021 LGAs; column 6 is each one's 2025 name matched via code. (Columns 4-5,
# the 2025 list, are not row-aligned with columns 1-2, so don't use them for matching.)
corr <- corr[3:nrow(corr), ]; name21_to_name25 <- setNames(corr[, 6], corr[, 2])
hdr <- 10; first <- which(mg[, 1] %in% "LGA (5YR)") + 1; total_row <- which(mg[, 1] %in% "Total")[1]
orow <- first:(total_row - 1)
dcol <- which(mg[hdr, ] %in% lga$lga)
dcode <- lga$code[match(mg[hdr, dcol], lga$lga)]
ocode <- lga$code[match(name21_to_name25[mg[orow, 1]], lga$lga)]
ocode[is.na(ocode)] <- lga$code[match(mg[orow, 1][is.na(ocode)], lga$lga)]
counts <- matrix(num(mg[orow, dcol]), nrow = length(orow)); counts[is.na(counts)] <- 0
is_lga_origin <- !is.na(ocode)
same <- outer(ocode, dcode, "==") & is_lga_origin; same[is.na(same)] <- FALSE
lga$arrivals <- colSums(counts * (is_lga_origin & !same))[match(lga$code, dcode)]
lga$overseas <- counts[which(mg[orow, 1] == "Overseas"), ][match(lga$code, dcode)]
dep <- tapply(rowSums(counts * (!same))[is_lga_origin], ocode[is_lga_origin], sum)
lga$departures <- as.numeric(dep[lga$code]); lga$departures[is.na(lga$departures)] <- 0
cat(sprintf("Census moves: %s arrivals, %s departures (should match)\n",
            format(sum(lga$arrivals, na.rm = TRUE), big.mark = ","), format(sum(lga$departures), big.mark = ",")))

# ---- Measures over the Census window (June 2016 to June 2021) ---------------------
lga$dw_added <- lga$dw2021 - lga$dw2016
lga$dw_growth <- lga$dw2021 / lga$dw2016 - 1
lga$pop_added <- lga$erp2021 - lga$erp2016
lga$pop_growth <- lga$erp2021 / lga$erp2016 - 1
lga$net_internal <- lga$arrivals - lga$departures
lga$net_internal_rate <- lga$net_internal / lga$erp2016
lga$arrivals_rate <- lga$arrivals / lga$erp2016
lga$departures_rate <- lga$departures / lga$erp2016
lga$overseas_rate <- lga$overseas / lga$erp2016
lga$people_per_new_dwelling <- ifelse(lga$dw_added > 0, lga$pop_added / lga$dw_added, NA)
lga$pop_per_dwelling_2016 <- lga$erp2016 / lga$dw2016
lga$small <- lga$erp2016 < small_lga
lga <- lga[!is.na(lga$dw2016) & !is.na(lga$erp2016) & lga$dw2016 > 0, ]

# Annual panels for timing: dwelling growth in year t vs population growth in other years
dw_panel <- do.call(rbind, lapply(setdiff(stock_years, min(stock_years)), function(y) data.frame(
  code = lga$code, year = y, dw_growth = lga[[paste0("dw", y)]] / lga[[paste0("dw", y - 1)]] - 1, pop = lga[[paste0("erp", y - 1)]])))
pop_panel <- do.call(rbind, lapply(erp_years[-1], function(y) data.frame(
  code = lga$code, year = y, pop_growth = lga[[paste0("erp", y)]] / lga[[paste0("erp", y - 1)]] - 1)))

saveRDS(list(lgas = lga, sa2 = sa2, alloc = alloc, dw_panel = dw_panel, pop_panel = pop_panel, small_lga = small_lga,
             stock_years = stock_years, erp_years = erp_years), "test/housing_test.rds")
cat(sprintf("Wrote test/housing_test.rds: %d LGAs (%d under %s people)\n", nrow(lga), sum(lga$small), format(small_lga, big.mark = ",")))

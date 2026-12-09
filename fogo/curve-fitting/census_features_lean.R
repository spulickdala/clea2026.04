# LEAN version: 12 census variables per LGA, picked for a plausible link to bin system / waste mix.
# Run line by line in the R console. Base R only, no packages needed.
#
# Before you start: setwd() to the folder holding this script AND the "2021 Census GCP ..." folder.
# For council names, also put lga_names.csv there (how to make it is explained in section 5).
#
# Why these 12 (one variable per idea, so they don't just repeat each other):
#   size ............ log10_pop
#   urban form ...... pct_separate_house  (the rest is mostly flats/semis)
#   tourism ......... pct_unoccupied_dwellings, pct_industry_accommodation_food
#   renters ......... pct_rented  (less garden, more turnover)
#   wealth .......... median_household_income_pw
#   age / household . median_age, average_household_size
#   remote / rural .. pct_indigenous, pct_industry_agriculture_forestry_fishing, pct_industry_mining
#   metro marker .... pct_commute_public_transport

# setwd("~/path/to/your/folder")
getwd()


# ---- 1. Find the data folder and CSV files ------------------------------------------
dirs <- list.dirs(".", recursive = FALSE, full.names = TRUE)
data_dir <- grep("2021 Census GCP", dirs, value = TRUE)[1]
if (is.na(data_dir)) stop("No folder starting with '2021 Census GCP' found in ", getwd(),
                          ". Use setwd() to the folder that contains it.")
csv_paths <- list.files(data_dir, pattern = "^2021Census_G[0-9]+[A-Z]?_AUST_LGA\\.csv$",
                        recursive = TRUE, full.names = TRUE)
names(csv_paths) <- sub("^2021Census_(G[0-9]+[A-Z]?)_AUST_LGA\\.csv$", "\\1", basename(csv_paths))
length(csv_paths)


# ---- 2. Read only the 6 tables needed -----------------------------------------------
# G01 population + Indigenous   G02 medians/averages   G36 dwelling structure
# G37 tenure                    G54C+G54D industry     G62 journey to work
needed <- c("G01", "G02", "G36", "G37", "G54C", "G54D", "G62")
missing_tables <- setdiff(needed, names(csv_paths))
if (length(missing_tables)) stop("Missing CSV files for: ", paste(missing_tables, collapse = ", "))

tables <- lapply(csv_paths[needed], read.csv, check.names = FALSE, stringsAsFactors = FALSE)
tables <- lapply(tables, function(t) {
  names(t)[1] <- "lga_code"          # first column is the LGA code
  t$lga_code <- trimws(t$lga_code)
  t
})
lga_codes <- tables$G01$lga_code
tables <- lapply(tables, function(t) t[match(lga_codes, t$lga_code), ])
sapply(tables, function(t) sum(is.na(t$lga_code)))     # all zeros = good
tables$G54 <- cbind(tables$G54C, tables$G54D[, -1, drop = FALSE])


# ---- 3. Helpers ---------------------------------------------------------------------
# g(table, cols...) adds up the named columns; pct(top, bottom) = 100 * top / bottom
g <- function(table, ...) {
  cols <- c(...)
  bad <- setdiff(cols, names(tables[[table]]))
  if (length(bad)) stop("Column(s) not found in ", table, ": ", paste(bad, collapse = ", "))
  Reduce(`+`, lapply(cols, function(cn) suppressWarnings(as.numeric(tables[[table]][[cn]]))))
}
pct <- function(num, den) ifelse(den > 0, 100 * num / den, NA_real_)


# ---- 4. Build the 12 variables ------------------------------------------------------
census <- data.frame(lga_code = lga_codes,
                     lga_code_num = suppressWarnings(as.integer(sub("^LGA", "", lga_codes))),
                     stringsAsFactors = FALSE)

pop <- g("G01", "Tot_P_P")
census$pop_total <- pop                       # raw count, kept for filtering only
census$log10_pop <- log10(pop)                # <- model variable

census$pct_indigenous <- pct(g("G01", "Indigenous_P_Tot_P"), pop)

occupied <- g("G36", "OPDs_Tot_OPDs_Dwellings")
census$pct_separate_house <- pct(g("G36", "OPDs_Separate_house_Dwellings"), occupied)
census$pct_unoccupied_dwellings <- pct(g("G36", "Unoccupied_PDs_Dwgs"), g("G36", "Total_PDs_Dwellings"))

census$pct_rented <- pct(g("G37", "R_Tot_Total"), g("G37", "Total_Total"))

census$median_household_income_pw <- g("G02", "Median_tot_hhd_inc_weekly")
census$median_age                 <- g("G02", "Median_age_persons")
census$average_household_size     <- g("G02", "Average_household_size")
# A median/average of 0 means "nothing reported" in tiny LGAs, so treat it as missing
for (v in c("median_household_income_pw", "median_age", "average_household_size")) {
  census[[v]][which(census[[v]] == 0)] <- NA
}

employed <- g("G54", "P_Tot_Tot")
census$pct_industry_agriculture_forestry_fishing <- pct(g("G54", "P_Ag_For_Fshg_Tot"), employed)
census$pct_industry_mining <- pct(g("G54", "P_Mining_Tot"), employed)
census$pct_industry_accommodation_food <- pct(g("G54", "P_Accom_food_Tot"), employed)

# One-method commuters only (people using 2-3 methods are in the bottom line but not the top)
commuters <- g("G62", "Tot_P")
census$pct_commute_public_transport <- pct(g("G62", "One_method_Train_P", "One_method_Bus_P",
                                             "One_method_Ferry_P", "One_met_Tram_or_lt_rail_P"), commuters)


# ---- 5. Add the LGA name ------------------------------------------------------------
# The data CSVs only hold codes. Names live in the DataPack's Metadata folder:
#   Metadata/2021Census_geog_desc_1st_release.xlsx  ->  tab "Non ABS Structures"
# Easiest route (no packages): open that tab in Excel, Save As CSV, name it lga_names.csv,
# and put it next to this script. Excel only saves the tab you are on, which is what you want.
# Alternative: if the readxl package is installed, the script finds the .xlsx by itself.
lk <- NULL
geog_xlsx <- list.files(".", pattern = "geog_desc.*\\.xlsx$", recursive = TRUE, full.names = TRUE)[1]
if (file.exists("census21_lga_geo.csv")) {
  lk <- read.csv("census21_lga_geo.csv", header = FALSE, colClasses = "character", fill = TRUE,
                 col.names = paste0("V", 1:20), na.strings = "")
} else if (requireNamespace("readxl", quietly = TRUE) && !is.na(geog_xlsx)) {
  sheets <- lapply(readxl::excel_sheets(geog_xlsx), function(s)
    as.data.frame(readxl::read_excel(geog_xlsx, sheet = s, col_names = FALSE, col_types = "text")))
  n_match <- sapply(sheets, function(s) max(sapply(s, function(x) sum(trimws(x) %in% census$lga_code))))
  lk <- sheets[[which.max(n_match)]]            # the tab that contains our LGA codes
}
if (is.null(lk)) stop("No LGA name lookup found. Save the 'Non ABS Structures' tab of ",
                      "2021Census_geog_desc_1st_release.xlsx as lga_names.csv next to this script.")

lk[] <- lapply(lk, function(x) trimws(as.character(x)))
code_col <- names(which.max(sapply(lk, function(x) sum(x %in% census$lga_code))))   # column holding LGA codes
rows <- lk[[code_col]] %in% census$lga_code
# Name column: the one headed Census_Name_2021 (found wherever the header row sits in the file)
hdr_row <- which(apply(lk, 1, function(r) any(grepl("^Census_Name", r))))[1]
if (!is.na(hdr_row)) {
  name_col <- names(lk)[grep("^Census_Name", unlist(lk[hdr_row, ]))[1]]
} else {
  # No such header found, so guess: the text column that sits beside the codes
  other_cols <- setdiff(names(lk), code_col)
  name_col <- other_cols[which.max(sapply(other_cols, function(cn)
    sum(grepl("[A-Za-z]", lk[[cn]][rows]) & !grepl("^LGA[0-9]", lk[[cn]][rows]))))]
}
c(code_col = code_col, name_col = name_col)   # which lookup columns were chosen
lga_lookup <- unique(data.frame(lga_code = lk[[code_col]][rows], lga_name = lk[[name_col]][rows],
                                stringsAsFactors = FALSE))
head(lga_lookup)                              # eyeball: code on the left, council name on the right
census$lga_name <- lga_lookup$lga_name[match(census$lga_code, lga_lookup$lga_code)]
sum(is.na(census$lga_name))                   # LGAs with no name found; ideally 0


# ---- 6. Tidy up and check -----------------------------------------------------------
census <- census[!is.na(census$pop_total) & census$pop_total > 0, ]   # drop zero-population codes
rownames(census) <- NULL
census <- census[, c("lga_code", "lga_code_num", "lga_name",
                     setdiff(names(census), c("lga_code", "lga_code_num", "lga_name")))]
dim(census)                                   # LGAs x 15 columns
head(census[, 1:6])

model_vars <- setdiff(names(census), c("lga_code", "lga_code_num", "lga_name", "pop_total"))
length(model_vars)                            # 12

# Missing values per variable
colSums(is.na(census[model_vars]))

# Any two variables more than 0.8 correlated? If so, they mostly say the same thing: keep one.
cors <- cor(census[model_vars], use = "pairwise.complete.obs")
high <- which(abs(cors) > 0.8 & upper.tri(cors), arr.ind = TRUE)
data.frame(var1 = rownames(cors)[high[, 1]], var2 = colnames(cors)[high[, 2]], r = round(cors[high], 2))

summary(census[model_vars])

write.csv(census, "census_lga_features_lean.csv", row.names = FALSE)
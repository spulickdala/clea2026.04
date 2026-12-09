# Add the 2021 Census LGA code, official name and area to the FOGO council table.
# Run line by line in the R console. Base R only, no packages needed.
#
# Put these in the working folder first (then setwd() there):
#   latest_FOGO_1.csv                (your FOGO table)
#   fogo_lga_correspondence.csv      (council + state -> LGA code/name/area, made for you)
# Optional last step also needs census_lga_features_lean.csv (from the census script).

# setwd("~/path/to/your/folder")
getwd()

fogo_file <- "latest_FOGO.csv"
corr_file <- "fogo_lga_correspondence.csv"


# ---- 1. Read the FOGO table ---------------------------------------------------------
# The spreadsheet export has two junk lines on top, a blank first column and blank trailing columns.
fogo <- read.csv(fogo_file, skip = 2, check.names = FALSE, stringsAsFactors = FALSE,
                 fileEncoding = "UTF-8-BOM")
fogo <- fogo[, nzchar(names(fogo)) & !grepl("^(X|V)[0-9.]*$", names(fogo)), drop = FALSE]
fogo <- fogo[!is.na(fogo$Council) & nzchar(trimws(fogo$Council)), ]
rownames(fogo) <- NULL
names(fogo)
nrow(fogo)                                    # 542 councils expected


# ---- 2. Read the correspondence file and attach it ----------------------------------
corr <- read.csv(corr_file, stringsAsFactors = FALSE, fileEncoding = "UTF-8")

# Match on council name + state (some names, like Latrobe, exist in two states)
key_fogo <- paste(trimws(fogo$Council), trimws(fogo$State), sep = "|")
key_corr <- paste(corr$council, corr$state, sep = "|")
i <- match(key_fogo, key_corr)

fogo$lga_code       <- corr$lga_code[i]
fogo$lga_name_2021  <- corr$lga_name_2021[i]
fogo$lga_area_sqkm  <- corr$area_sqkm[i]
fogo$lga_match_type <- corr$match_type[i]
fogo$lga_note       <- corr$note[i]


# ---- 3. Check the result ------------------------------------------------------------
sum(is.na(i))                                 # councils with no match; should be 0
fogo[is.na(i), c("Council", "State")]         # if not 0, add them to the correspondence file

table(fogo$lga_match_type, useNA = "ifany")   # exact / normalised / manual

# The 6 hand-mapped councils (renames, spelling, boundary changes): worth a glance
fogo[which(fogo$lga_match_type == "manual"), c("Council", "State", "lga_name_2021", "lga_note")]

# Two councils share one LGA code (Groote Archipelago was split from East Arnhem in 2025)
fogo[fogo$lga_code %in% fogo$lga_code[duplicated(fogo$lga_code)], c("Council", "State", "lga_code")]

write.csv(fogo, "latest_FOGO_with_lga.csv", row.names = FALSE, na = "", fileEncoding = "UTF-8")


# ---- 4. Optional: attach the census variables too ----------------------------------
if (file.exists("census_lga_features_lean.csv")) {
  census <- read.csv("census_lga_features_lean.csv", stringsAsFactors = FALSE)
  census_cols <- setdiff(names(census), c("lga_code", "lga_name"))
  m <- match(fogo$lga_code, census$lga_code)
  census_part <- census[m, census_cols, drop = FALSE]
  rownames(census_part) <- NULL               # avoids clashes when two councils share one LGA
  fogo_census <- cbind(fogo, census_part)
  # Density from census population and the LGA area in the correspondence file
  fogo_census$log10_pop_density <- log10(fogo_census$pop_total / fogo_census$lga_area_sqkm)
  rownames(fogo_census) <- NULL
  sum(is.na(m))                               # FOGO councils with no census row; should be 0
  dim(fogo_census)
  write.csv(fogo_census, "latest_FOGO_with_lga_census.csv", row.names = FALSE, na = "",
            fileEncoding = "UTF-8")
}


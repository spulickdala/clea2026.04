# Build ONE table of 2021 Census General Community Profile (GCP) features, one row per LGA.
# Run it line by line (or block by block) in the R console. Base R only, no packages needed.
#
# Before you start:
#   1. setwd() to the folder that contains this script AND the "2021 Census GCP ..." folder.
#   2. Run from the top. Each section ends with a quick check you can eyeball.
#
# Result: a data frame called `census` and a file census_lga_features.csv
#   - variables starting pct_ are percentages (0-100)
#   - median_ / average_ variables are the Census's own medians and averages (no % possible)
#   - pop_total is a raw count; log10_pop is its log (better for distance-based models)

# setwd("~/path/to/your/folder")
getwd()


# ---- 1. Find the data folder and the CSV files --------------------------------------
dirs <- list.dirs(".", recursive = FALSE, full.names = TRUE)
data_dir <- grep("2021 Census GCP", dirs, value = TRUE)[1]
if (is.na(data_dir)) stop("No folder starting with '2021 Census GCP' found in ", getwd(),
                          ". Use setwd() to the folder that contains it.")
data_dir

csv_paths <- list.files(data_dir, pattern = "^2021Census_G[0-9]+[A-Z]?_AUST_LGA\\.csv$",
                        recursive = TRUE, full.names = TRUE)
names(csv_paths) <- sub("^2021Census_(G[0-9]+[A-Z]?)_AUST_LGA\\.csv$", "\\1", basename(csv_paths))
length(csv_paths)   # about 119 files expected


# ---- 2. Read only the tables we need ------------------------------------------------
# G01 basics (age, Indigenous, birthplace, language, schooling)
# G02 medians and averages (income, rent, mortgage, age, household size)
# G29 family composition              G33 household income
# G34 motor vehicles                  G35 household size
# G36 dwelling structure              G37 tenure (owned / rented)
# G43 labour force, qualifications, migration
# G54C + G54D industry of employment  G62 method of travel to work
needed <- c("G01", "G02", "G29", "G33", "G34", "G35", "G36", "G37",
            "G43", "G54C", "G54D", "G62")
missing_tables <- setdiff(needed, names(csv_paths))
if (length(missing_tables)) stop("Missing CSV files for: ", paste(missing_tables, collapse = ", "))

tables <- lapply(csv_paths[needed], read.csv, check.names = FALSE, stringsAsFactors = FALSE)

# First column of every file is the LGA code. Call it lga_code and tidy it.
tables <- lapply(tables, function(t) {
  names(t)[1] <- "lga_code"
  t$lga_code <- trimws(t$lga_code)
  t
})

# Put every table in the same row order as G01, then check nothing is missing.
lga_codes <- tables$G01$lga_code
tables <- lapply(tables, function(t) t[match(lga_codes, t$lga_code), ])
sapply(tables, function(t) sum(is.na(t$lga_code)))   # all zeros = good

# Industry is split over two files, so glue them into one table called G54.
tables$G54 <- cbind(tables$G54C, tables$G54D[, -1, drop = FALSE])

sapply(tables, dim)   # rows = LGAs, columns = variables in each table


# ---- 3. Two small helpers -----------------------------------------------------------
# g("G01", "colA", "colB") adds up the named columns of one table (row by row).
g <- function(table, ...) {
  cols <- c(...)
  bad <- setdiff(cols, names(tables[[table]]))
  if (length(bad)) stop("Column(s) not found in ", table, ": ", paste(bad, collapse = ", "))
  Reduce(`+`, lapply(cols, function(cn) suppressWarnings(as.numeric(tables[[table]][[cn]]))))
}
# pct(top, bottom) gives 100 * top / bottom, or NA when the bottom is zero.
pct <- function(num, den) ifelse(den > 0, 100 * num / den, NA_real_)


# ---- 4. Start the output table ------------------------------------------------------
census <- data.frame(lga_code = lga_codes,
                     lga_code_num = suppressWarnings(as.integer(sub("^LGA", "", lga_codes))),
                     stringsAsFactors = FALSE)


# ---- 5. Population and demographics (G01) -------------------------------------------
pop <- g("G01", "Tot_P_P")
census$pop_total <- pop
census$log10_pop <- log10(pop)

census$pct_age_0_14    <- pct(g("G01", "Age_0_4_yr_P", "Age_5_14_yr_P"), pop)
census$pct_age_15_24   <- pct(g("G01", "Age_15_19_yr_P", "Age_20_24_yr_P"), pop)
census$pct_age_25_44   <- pct(g("G01", "Age_25_34_yr_P", "Age_35_44_yr_P"), pop)
census$pct_age_45_64   <- pct(g("G01", "Age_45_54_yr_P", "Age_55_64_yr_P"), pop)
census$pct_age_65_plus <- pct(g("G01", "Age_65_74_yr_P", "Age_75_84_yr_P", "Age_85ov_P"), pop)

census$pct_indigenous  <- pct(g("G01", "Indigenous_P_Tot_P"), pop)
# "Not stated" is left out of the bottom line for birthplace and language
census$pct_born_overseas <- pct(g("G01", "Birthplace_Elsewhere_P"),
                                g("G01", "Birthplace_Australia_P", "Birthplace_Elsewhere_P"))
census$pct_english_only_at_home <- pct(g("G01", "Lang_used_home_Eng_only_P"),
                                       g("G01", "Lang_used_home_Eng_only_P", "Lang_used_home_Oth_Lang_P"))
census$pct_australian_citizen <- pct(g("G01", "Australian_citizen_P"), pop)

# Year 12 completion among people no longer at school (all six answer categories on the bottom)
census$pct_completed_year12 <- pct(g("G01", "High_yr_schl_comp_Yr_12_eq_P"),
                                   g("G01", "High_yr_schl_comp_Yr_12_eq_P", "High_yr_schl_comp_Yr_11_eq_P",
                                     "High_yr_schl_comp_Yr_10_eq_P", "High_yr_schl_comp_Yr_9_eq_P",
                                     "High_yr_schl_comp_Yr_8_belw_P", "High_yr_schl_comp_D_n_g_sch_P"))
# People in non-private dwellings (aged care, hostels, etc.)
census$pct_in_non_private_dwellings <- pct(g("G01", "Count_Persons_other_dwgs_P"),
                                           g("G01", "Count_psns_occ_priv_dwgs_P", "Count_Persons_other_dwgs_P"))
head(census[, 1:8])


# ---- 6. Medians and averages (G02) - these cannot be turned into % -------------------
census$median_age                 <- g("G02", "Median_age_persons")
census$median_personal_income_pw  <- g("G02", "Median_tot_prsnl_inc_weekly")
census$median_family_income_pw    <- g("G02", "Median_tot_fam_inc_weekly")
census$median_household_income_pw <- g("G02", "Median_tot_hhd_inc_weekly")
census$median_rent_pw             <- g("G02", "Median_rent_weekly")
census$median_mortgage_pm         <- g("G02", "Median_mortgage_repay_monthly")
census$average_household_size     <- g("G02", "Average_household_size")
census$average_persons_per_bedroom <- g("G02", "Average_num_psns_per_bedroom")

# A median of 0 means "nothing to report" (e.g. no renters), so treat it as missing.
median_cols <- grep("^(median|average)_", names(census), value = TRUE)
for (v in median_cols) census[[v]][which(census[[v]] == 0)] <- NA


# ---- 7. Dwellings (G36) -------------------------------------------------------------
occupied <- g("G36", "OPDs_Tot_OPDs_Dwellings")
census$pct_separate_house   <- pct(g("G36", "OPDs_Separate_house_Dwellings"), occupied)
census$pct_semi_terrace     <- pct(g("G36", "OPDs_SD_r_t_h_th_Tot_Dwgs"), occupied)
census$pct_flat_apartment   <- pct(g("G36", "OPDs_Flt_apart_Tot_Dwgs"), occupied)
census$pct_flat_4plus_storeys <- pct(g("G36", "OPDs_F_ap_I_4to8_sty_blk_Ds", "OPDs_F_ap_I_9_m_sty_blk_Ds"), occupied)
census$pct_other_dwelling   <- pct(g("G36", "OPDs_Other_dwelling_Tot_Dwgs"), occupied)
# Share of ALL private dwellings that were empty on Census night (holiday homes, vacancies)
census$pct_unoccupied_dwellings <- pct(g("G36", "Unoccupied_PDs_Dwgs"), g("G36", "Total_PDs_Dwellings"))


# ---- 8. Tenure (G37) ----------------------------------------------------------------
tenure_total <- g("G37", "Total_Total")
census$pct_owned_outright   <- pct(g("G37", "O_OR_Total"), tenure_total)
census$pct_owned_mortgage   <- pct(g("G37", "O_MTG_Total"), tenure_total)
census$pct_rented           <- pct(g("G37", "R_Tot_Total"), tenure_total)
# State housing authority + community housing provider
census$pct_social_housing   <- pct(g("G37", "R_ST_h_auth_Total", "R_Com_Hp_Total"), tenure_total)


# ---- 9. Households, vehicles, income, families (G35, G34, G33, G29) -----------------
hh_total <- g("G35", "Total_Total")
census$pct_lone_person_households <- pct(g("G35", "Num_Psns_UR_1_Total"), hh_total)
census$pct_households_5plus_people <- pct(g("G35", "Num_Psns_UR_5_Total", "Num_Psns_UR_6mo_Total"), hh_total)

veh_total <- g("G34", "Total_dwelings")
census$pct_no_vehicle     <- pct(g("G34", "Num_MVs_per_dweling_0_MVs"), veh_total)
census$pct_3plus_vehicles <- pct(g("G34", "Num_MVs_per_dweling_3_MVs", "Num_MVs_per_dweling_4mo_MVs"), veh_total)

inc_total <- g("G33", "Tot_Tot")
census$pct_hh_income_under_650pw <- pct(g("G33", "Negative_Nil_income_Tot", "HI_1_149_Tot", "HI_150_299_Tot",
                                          "HI_300_399_Tot", "HI_400_499_Tot", "HI_500_649_Tot"), inc_total)
census$pct_hh_income_3000plus_pw <- pct(g("G33", "HI_3000_3499_Tot", "HI_3500_3999_Tot", "HI_4000_more_Tot"), inc_total)

fam_total <- g("G29", "Total_F")
census$pct_one_parent_families <- pct(g("G29", "OPF_Total_F"), fam_total)
census$pct_couple_families_with_children <- pct(g("G29", "CF_Total_F") - g("G29", "CF_no_children_F"), fam_total)


# ---- 10. Work, education, mobility (G43) --------------------------------------------
# These three are already percentages in the Census, so they are copied as they are.
census$pct_unemployment_rate   <- g("G43", "Percent_Unem_loyment_P")
census$pct_labour_force_participation <- g("G43", "Percnt_LabForc_prticipation_P")
census$pct_employment_to_population   <- g("G43", "Percnt_Employment_to_populn_P")

pop15 <- g("G43", "P_15_yrs_over_P")
census$pct_bachelor_or_higher <- pct(g("G43", "non_sch_qual_PostGrad_Dgre_P", "non_sch_qual_Gr_Dip_Gr_Crt_P",
                                       "non_sch_qual_Bchelr_Degree_P"), pop15)
census$pct_vocational_certificate <- pct(g("G43", "non_sch_qual_CertTot_Level_P"), pop15)
# Share who lived at a different address five years ago (stated answers only)
census$pct_moved_in_last_5_years <- pct(g("G43", "Mign_Lvd_Diff_add_5_yrs_ago_P"),
                                        g("G43", "Migtn_Lvd_sme_add_5_yrs_ago_P", "Mign_Lvd_Diff_add_5_yrs_ago_P"))


# ---- 11. Industry of employment (G54) -----------------------------------------------
employed <- g("G54", "P_Tot_Tot")
industries <- c(agriculture_forestry_fishing = "P_Ag_For_Fshg_Tot",
                mining = "P_Mining_Tot",
                manufacturing = "P_Manufact_Tot",
                electricity_gas_water_waste = "P_El_Gas_Wt_Waste_Tot",
                construction = "P_Constru_Tot",
                wholesale_trade = "P_WhlesaleTde_Tot",
                retail_trade = "P_RetTde_Tot",
                accommodation_food = "P_Accom_food_Tot",
                transport_postal_warehousing = "P_Trans_post_wrehsg_Tot",
                information_media_telecom = "P_Info_media_teleco_Tot",
                finance_insurance = "P_Fin_Insur_Tot",
                rental_hiring_real_estate = "P_RtnHir_REst_Tot",
                professional_scientific_technical = "P_Pro_scien_tec_Tot",
                administrative_support = "P_Admin_supp_Tot",
                public_administration_safety = "P_Public_admin_sfty_Tot",
                education_training = "P_Educ_trng_Tot",
                health_care_social_assistance = "P_HlthCare_SocAs_Tot",
                arts_recreation = "P_Art_recn_Tot",
                other_services = "P_Oth_scs_Tot")
for (nm in names(industries)) {
  census[[paste0("pct_industry_", nm)]] <- pct(g("G54", industries[[nm]]), employed)
}


# ---- 12. Journey to work (G62) ------------------------------------------------------
# "One method" columns only, so people using 2-3 methods are in the bottom line but not the top.
commuters <- g("G62", "Tot_P")
census$pct_commute_car <- pct(g("G62", "One_method_Car_as_driver_P", "One_method_Car_as_passenger_P"), commuters)
census$pct_commute_public_transport <- pct(g("G62", "One_method_Train_P", "One_method_Bus_P",
                                             "One_method_Ferry_P", "One_met_Tram_or_lt_rail_P"), commuters)
census$pct_worked_from_home <- pct(g("G62", "Worked_home_P"), commuters)


# ---- 13. Tidy up and check ----------------------------------------------------------
# Drop LGAs with no population (non-geographic codes such as "No usual address")
census <- census[!is.na(census$pop_total) & census$pop_total > 0, ]
rownames(census) <- NULL
dim(census)

# Every pct_ column should sit between 0 and 100 - this should print character(0)
pct_cols <- grep("^pct_", names(census), value = TRUE)
pct_cols[sapply(census[pct_cols], function(x) any(x < 0 | x > 100, na.rm = TRUE))]

# How many missing values per column? (small remote LGAs will have a few)
miss <- colSums(is.na(census))
miss[miss > 0]

summary(census[, c("pop_total", "pct_indigenous", "pct_separate_house", "pct_rented",
                   "median_household_income_pw")])

write.csv(census, "census_lga_features.csv", row.names = FALSE)


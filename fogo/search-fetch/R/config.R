# config.R -- shared settings. Tweak here, not in the other scripts.
# Run all scripts from the project root:  Rscript R/01_select_pilot.R

suppressPackageStartupMessages({
  library(readr); library(dplyr); library(stringr); library(tidyr)
})

# ---- paths -----------------------------------------------------------------
path_master   <- "lga_to_sa4.csv"                           # the locked master list
path_pilot    <- "data/pilot_councils.csv"
path_queries  <- "data/queries.csv"
path_results  <- "data/results.csv"             # one row per council (filled from searches)
path_events   <- "data/events.csv"              # one row per milestone
path_workbook <- "output/fogo_pilot.xlsx"

# ---- full-run paths ----------------------------------------------------------
dir_todo      <- "data/batches/todo"            # one CSV of councils per batch (made by 04)
dir_queries   <- "data/batches/queries"         # queries per batch (made by 05)
dir_done      <- "data/batches/done"            # worker output: <batch>_results.csv + <batch>_events.csv
path_progress <- "data/progress.csv"            # which councils are done / need review
path_results_all  <- "data/results_all.csv"     # merged results (all batches + pilot)
path_events_all   <- "data/events_all.csv"
path_workbook_all <- "output/fogo_all.xlsx"
batch_size    <- 20                             # councils per batch (kept within one state)

# ---- per-council budget (see WORKER_PROTOCOL.md) ------------------------------
max_searches_per_council <- 8
max_fetches_per_council  <- 6

# ---- pilot sampling --------------------------------------------------------
pilot_seed  <- 2026
pilot_alloc <- c(NSW = 4, Vic = 4, Qld = 4, WA = 2, SA = 2, Tas = 1, NT = 1)  # 18, plus forced below = 20
# Councils to always include (exact names from the master list), e.g. c("Mosman")
pilot_force <- c("Mandurah", "Penrith")  # ensure some large metro councils

# ---- allowed values (used for validation + Excel dropdowns) ----------------
allowed_status <- c("Rolled out", "Announced", "Trial", "GO only",
                    "None found", "N/A - no council", "Unknown")
allowed_conf   <- c("High", "Medium", "Low")
allowed_cover  <- c("Whole council", "Partial", "Unknown")
allowed_prec   <- c("Day", "Month", "Year", "Unknown")
allowed_srctype <- c("Newsletter","Council site", "Council minutes", "News", "Other")
allowed_event  <- c("Announced", "Trial started", "Rolled out", "Expanded", "Paused or ended")
allowed_method <- c("Page fetched", "Search result only", "Not found")

# ---- fixed column order for worker output (every batch must match) -----------
results_cols <- c("lga","status","year_started","year_announced","planned_start","date_precision",
  "coverage","bin_lid_colour","accepted_materials","collection_frequency","opt_in_or_paid",
  "primary_url","source_type","page_title","source_date","evidence_quote","archive_link",
  "secondary_urls","search_query_used","pass_found","evidence_method","confidence",
  "confidence_reason","conflict_flag","date_checked","notes","council_domain")
events_cols <- c("lga","event_type","event_date","date_precision","coverage_affected","source_url",
  "source_type","source_date","evidence_quote","archive_link","confidence","notes")

# ---- state lookup ----------------------------------------------------------
# Used when the LGA name has no "(NSW)"-style suffix. Add/fix entries if the
# script reports UNRESOLVED.
sa4_state <- c(
  "Adelaide - Central and Hills"="SA","Adelaide - North"="SA","Adelaide - South"="SA",
  "Adelaide - West"="SA","Barossa - Yorke - Mid North"="SA","South Australia - Outback"="SA",
  "South Australia - South East"="SA",
  "Australian Capital Territory"="ACT",
  "Ballarat"="Vic","Bendigo"="Vic","Geelong"="Vic","Hume"="Vic","Latrobe - Gippsland"="Vic",
  "Melbourne - Inner"="Vic","Melbourne - Inner East"="Vic","Melbourne - Inner South"="Vic",
  "Melbourne - North East"="Vic","Melbourne - North West"="Vic","Melbourne - Outer East"="Vic",
  "Melbourne - South East"="Vic","Melbourne - West"="Vic","Mornington Peninsula"="Vic",
  "Shepparton"="Vic","North West"="Vic","Warrnambool and South West"="Vic",
  "Brisbane - East"="Qld","Brisbane - North"="Qld","Brisbane - South"="Qld","Brisbane - West"="Qld",
  "Brisbane Inner City"="Qld","Cairns"="Qld","Central Queensland"="Qld",
  "Darling Downs - Maranoa"="Qld","Gold Coast"="Qld","Ipswich"="Qld","Logan - Beaudesert"="Qld",
  "Mackay - Isaac - Whitsunday"="Qld","Moreton Bay - North"="Qld","Moreton Bay - South"="Qld",
  "Queensland - Outback"="Qld","Sunshine Coast"="Qld","Toowoomba"="Qld","Townsville"="Qld",
  "Wide Bay"="Qld",
  "Bunbury"="WA","Mandurah"="WA","Perth - Inner"="WA","Perth - North East"="WA",
  "Perth - North West"="WA","Perth - South East"="WA","Perth - South West"="WA",
  "Western Australia - Outback (North)"="WA","Western Australia - Outback (South)"="WA",
  "Western Australia - Wheat Belt"="WA",
  "Hobart"="Tas","Launceston and North East"="Tas","South East"="Tas","West and North West"="Tas",
  "Darwin"="NT","Northern Territory - Outback"="NT",
  "Other Territories"="OT",
  "Capital Region"="NSW","Central Coast"="NSW","Central West"="NSW","Coffs Harbour - Grafton"="NSW",
  "Far West and Orana"="NSW","Hunter Valley exc Newcastle"="NSW","Illawarra"="NSW",
  "Mid North Coast"="NSW","Murray"="NSW","New England and North West"="NSW",
  "Newcastle and Lake Macquarie"="NSW","Richmond - Tweed"="NSW","Riverina"="NSW",
  "Southern Highlands and Shoalhaven"="NSW",
  "Sydney - Baulkham Hills and Hawkesbury"="NSW","Sydney - Blacktown"="NSW",
  "Sydney - City and Inner South"="NSW","Sydney - Eastern Suburbs"="NSW",
  "Sydney - Inner South West"="NSW","Sydney - Inner West"="NSW",
  "Sydney - North Sydney and Hornsby"="NSW","Sydney - Northern Beaches"="NSW",
  "Sydney - Outer South West"="NSW","Sydney - Outer West and Blue Mountains"="NSW",
  "Sydney - Parramatta"="NSW","Sydney - Ryde"="NSW","Sydney - South West"="NSW",
  "Sydney - Sutherland"="NSW"
)

# ---- helper: load the master list with State + flags -----------------------
load_master <- function(path = path_master) {
  m <- read_csv(path, show_col_types = FALSE) |>
    rename(lga = `LGA name`, sa4 = `SA4 name`, sa4_overlap_pct = `% overlap`)
  m |>
    mutate(
      suffix_state = str_match(lga, "\\((NSW|Vic|Qld|WA|SA|Tas|NT|ACT)\\)$")[, 2],
      state = coalesce(suffix_state, unname(sa4_state[sa4]), "UNRESOLVED"),
      unincorporated = str_starts(lga, "Unincorporated")
    ) |>
    select(-suffix_state)
}

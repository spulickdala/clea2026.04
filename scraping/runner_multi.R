source("crawl_council_reports.R")

registry <- read.csv(
  "data/lgas/council_seeds.csv",
  stringsAsFactors = FALSE
)

checked <- run_council_reports(
  "validate-seeds",
  seeds = "data/lgas/council_seeds.csv",
  output = "data/lgas/council_seeds_checked.csv",
  config = "crawler_config.local.json",
  limit = nrow(registry)
)

table(checked$validation_status)

ready <- checked[
  checked$validation_status == "validated",
  ,
  drop = FALSE
]

needs_fix <- checked[
  checked$validation_status != "validated",
  ,
  drop = FALSE
]

write.csv(
  ready,
  "data/lgas/council_seeds_ready.csv",
  row.names = FALSE
)

write.csv(
  needs_fix,
  "data/lgas/council_seeds_needing_attention.csv",
  row.names = FALSE
)

stopifnot(nrow(ready) > 0)

run_council_reports(
  "crawl",
  seeds = "data/lgas/council_seeds_ready.csv",
  config = "crawler_config.local.json",
  output_dir = "data/crawl-r-national",
  all = TRUE,
  start_year = 2010,
  max_pages = 250,
  retry_failed = TRUE
)

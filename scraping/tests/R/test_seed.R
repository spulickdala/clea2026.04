root <- normalizePath(file.path(dirname(sub("^--file=", "", grep("^--file=", commandArgs(), value=TRUE)[1])), "../.."))
.libPaths(c(file.path(root, ".r-library"), .libPaths()))
source(file.path(root, "src/R/crawler.R"))
stopifnot(identical(seed_columns, c("council_id","council_name","state_territory","lga_code","lga_code_year","seed_url","canonical_url","source_file","source_reference","active_from","active_to","predecessor_ids","successor_ids","validation_status","notes")))
out <- file.path(tempdir(), "r-seeds.csv")
rows <- extract_seeds(file.path(root, "data/lgas"), out)
stopifnot(identical(slug("Cabonne Council"), "cabonne-council"))
stopifnot(identical(as.integer(table(factor(rows$state_territory, levels = c("NSW","NT","QLD","SA","TAS","VIC","WA")))), c(128L,19L,78L,68L,29L,79L,139L)))
stopifnot("wa-shire-of-bridgetown-greenbushes" %in% rows$council_id)
stopifnot("wa-shire-of-wyndham-east-kimberley" %in% rows$council_id)
stopifnot(rows$council_name[rows$council_id == "tas-sorell-council"] == "Sorell Council")
stopifnot(all(!nzchar(rows$seed_url[rows$state_territory == "SA"])))
stopifnot(all(!nzchar(rows$canonical_url[grepl("\\s", rows$seed_url)])))
stopifnot(nrow(rows) > 100, any(rows$state_territory == "WA"), any(rows$state_territory == "NSW"), any(rows$validation_status == "needs_resolution"), file.exists(sub("\\.csv$", "_audit.csv", out)))
audit <- utils::read.csv(sub("\\.csv$", "_audit.csv", out), stringsAsFactors = FALSE)
stopifnot("wa-town-of-bassendean" %in% rows$council_id)
stopifnot(rows$seed_url[rows$council_id == "wa-shire-of-broomehill-tambellup"] == "http://ShireBT.wa.gov.au")
sa <- rows[which(rows$state_territory == "SA")[1], , drop = FALSE]
supp <- sa; supp$source_file <- "manual-test.csv"; supp$source_reference <- "synthetic TEST manual source"
supp$seed_url <- "https://example.test/council"; supp$canonical_url <- "https://spoofed.test/"
supp$validation_status <- "validated"
supp_path <- file.path(tempdir(), "supplement.csv"); write_csv(supp, supp_path)
combined <- extract_seeds(file.path(root, "data/lgas"), file.path(tempdir(), "supplemented.csv"), supp_path)
resolved <- combined[combined$council_id == sa$council_id, , drop = FALSE]
stopifnot(nrow(resolved) == 1L, resolved$seed_url == supp$seed_url,
          resolved$canonical_url == "https://example.test/council", resolved$validation_status == "unvalidated",
          grepl("manual-test.csv", resolved$source_file, fixed = TRUE), grepl(sa$source_file, resolved$source_file, fixed = TRUE))
supp$seed_url <- "https://different.test/"; supp$council_id <- rows$council_id[which(rows$state_territory == "NSW")[1]]
supp$council_name <- rows$council_name[which(rows$state_territory == "NSW")[1]]; supp$state_territory <- "NSW"
write_csv(supp, supp_path)
err <- tryCatch(extract_seeds(file.path(root, "data/lgas"), file.path(tempdir(), "conflict.csv"), supp_path), error = function(e) e)
stopifnot(inherits(err, "error"))
cat("seed tests passed\n")

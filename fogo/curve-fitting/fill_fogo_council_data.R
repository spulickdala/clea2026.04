# Run line by line in R from this folder, or source("fill_fogo_council_data.R").
# setwd("/path/to/fogo/curve-fitting")
if (!requireNamespace("rpart", quietly = TRUE)) install.packages("rpart")
library(rpart)
set.seed(2026)

input_file <- "latest_FOGO_with_lga_census.csv"
output_file <- "latest_FOGO_with_lga_census_filled.csv"
prediction_fy <- 2025L  # FY ending year for councils without a stable waste year.
confidence_cutoff <- 0.65
waste_interval_level <- 0.90
neighbour_counts <- c(3L, 5L, 9L, 15L, 25L)
bin_types <- c("2-bin", "GO + 2-bin", "Other")
waste_columns <- c("Dry recycling / yellow bin (%)", "Residual / red bin (%)",
                   "Organics / green bin (%)")
census_columns <- c("log10_pop", "log10_pop_density", "pct_separate_house",
                    "pct_unoccupied_dwellings", "pct_rented", "median_household_income_pw",
                    "median_age", "average_household_size", "pct_indigenous",
                    "pct_industry_agriculture_forestry_fishing", "pct_industry_mining",
                    "pct_industry_accommodation_food", "pct_commute_public_transport")

# Read every field as text so identifiers, blanks and observed percentages survive export.
input <- read.csv(input_file, colClasses = "character", check.names = FALSE,
                  na.strings = NULL, fileEncoding = "UTF-8-BOM")
required <- c("Council", "State", "Previous bin type", "Past rollout (FY)",
              "Announced rollout (FY)", "Latest stable waste year", census_columns, waste_columns)
stopifnot(all(required %in% names(input)))
rows <- seq_len(nrow(input))
state <- trimws(input$State)
system <- trimws(input[["Previous bin type"]])
missing_shares <- rowSums(input[waste_columns] == "")
stopifnot(all(missing_shares %in% c(0L, 3L)))
has_waste <- missing_shares == 0L
census <- as.data.frame(lapply(input[census_columns], as.numeric))
shares <- as.matrix(as.data.frame(lapply(input[waste_columns], function(x) {
  as.numeric(sub("%$", "", x))
})))
stopifnot(all(is.finite(shares[has_waste, ])), all(shares[has_waste, ] >= 0),
          all(abs(rowSums(shares[has_waste, ]) - 100) <= 0.11))
# Normalise small rounding differences for training only. Validation scores use the observed cells.
composition <- shares / rowSums(shares) * 100
cat(nrow(input), "councils,", sum(system == "Unknown"), "unknown systems, and",
    sum(!has_waste), "missing waste profiles\n")

# Parse FY labels and use the past rollout date when both past and announced dates are supplied.
fy_end <- function(text) {
  text <- trimws(text)
  has_fy <- grepl("FY[0-9]{2}-[0-9]{2}", text)
  has_year <- grepl("20[0-9]{2}", text)
  year <- rep(NA_integer_, length(text))
  year[has_year] <- as.integer(sub("^.*?(20[0-9]{2}).*$", "\\1", text[has_year], perl = TRUE))
  year[has_fy] <- 2000L + as.integer(sub("^.*?FY[0-9]{2}-([0-9]{2}).*$", "\\1",
                                          text[has_fy], perl = TRUE))
  # A Pre-FY date means the rollout was in place by the preceding FY.
  year[grepl("^Pre-", text)] <- year[grepl("^Pre-", text)] - 1L
  if (any(nzchar(text) & is.na(year))) stop("Unrecognised rollout or waste-year label.")
  year
}
past <- fy_end(input[["Past rollout (FY)"]])
announced <- fy_end(input[["Announced rollout (FY)"]])
rollout <- ifelse(is.na(past), announced, past)
waste_year <- fy_end(input[["Latest stable waste year"]])
stopifnot(all(is.finite(waste_year[has_waste])))
waste_year[is.na(waste_year)] <- prediction_fy
fogo_in_place <- !is.na(rollout) & rollout <= waste_year
years_since_rollout <- ifelse(fogo_in_place, waste_year - rollout, 0)
# Burnside uses FOGO donors because the observed Other councils all predate FOGO.
fogo_only_override <- input$Council == "Burnside" & state == "SA"
stopifnot(all(fogo_in_place[fogo_only_override]))

# Household kerbside services reported in the Queensland 2024–25 Annual Waste Survey (CC BY 4.0).
# https://www.data.qld.gov.au/dataset/local-government-waste-collection-services/resource/7eccf0cd-09f3-4a6d-a29b-77adfb379f9e
# The 37 yellow and 11 green entries match the state report's counts of councils operating each service.
qld_bin_services <- list(
  red_only = c("Aurukun", "Barcaldine", "Barcoo", "Blackall Tambo", "Boulia", "Bulloo",
               "Burke", "Carpentaria", "Charters Towers", "Cloncurry", "Cook", "Croydon",
               "Diamantina", "Doomadgee", "Etheridge", "Flinders (Qld)", "Hope Vale",
               "Kowanyama", "Lockhart River", "Longreach", "Mapoon", "Maranoa", "Mareeba",
               "McKinlay", "Mornington", "Murweh", "Napranum", "North Burnett",
               "Northern Peninsula Area", "Palm Island", "Paroo", "Pormpuraaw", "Quilpie",
               "Richmond", "Torres", "Torres Strait Island", "Winton", "Woorabinda",
               "Wujal Wujal", "Yarrabah"),
  red_yellow = c("Balonne", "Banana", "Bundaberg", "Cairns", "Cassowary Coast",
                 "Central Highlands (Qld)", "Cherbourg", "Douglas", "Fraser Coast",
                 "Gladstone", "Goondiwindi", "Gympie", "Hinchinbrook", "Isaac", "Livingstone",
                 "Mackay", "Mount Isa", "Rockhampton", "Scenic Rim", "Somerset", "South Burnett",
                 "Southern Downs", "Tablelands", "Townsville", "Western Downs", "Whitsunday"),
  red_yellow_green = c("Brisbane", "Burdekin", "Gold Coast", "Ipswich", "Lockyer Valley",
                       "Logan", "Moreton Bay", "Noosa", "Redland", "Sunshine Coast", "Toowoomba")
)
service_profile <- rep(NA_character_, nrow(input))
for (profile in names(qld_bin_services)) {
  on_record <- state == "QLD" & waste_year == 2025L & input$Council %in% qld_bin_services[[profile]]
  service_profile[on_record] <- profile
}

# WA Waste Authority, LG Waste Services, 2024–25: these councils reported only mixed kerbside waste.
# https://www.wasteauthority.wa.gov.au/images/resources/files/2026/09/LG_waste_services_2019_to_June_2025.xlsx
wa_red_only <- c("Ashburton", "Carnamah", "Carnarvon", "Chapman Valley", "Coolgardie", "Cue",
                 "Derby-West Kimberley", "Dundas", "Exmouth", "Greater Geraldton", "Halls Creek",
                 "Irwin", "Kellerberrin", "Laverton", "Leonora", "Meekatharra", "Menzies",
                 "Mingenew", "Morawa", "Mount Magnet", "Murchison", "Ngaanyatjarraku", "Northampton",
                 "Nungarin", "Perenjori", "Sandstone", "Shark Bay", "Tammin", "Three Springs",
                 "Upper Gascoyne", "Westonia", "Wiluna", "Wyalkatchem", "Wyndham-East Kimberley",
                 "Yalgoo")
on_record <- state == "WA" & waste_year == 2025L & input$Council %in% wa_red_only
service_profile[on_record] <- "red_only"
red_only <- service_profile %in% "red_only"
# Before FOGO, independently reported red-only services belong to Other for both models.
service_reclassified <- red_only & !fogo_in_place & system != "Other"
system[service_reclassified] <- "Other"
labelled <- system %in% bin_types
unknown <- system == "Unknown"
available_streams <- cbind(yellow = !red_only, red = TRUE,
                           green = !service_profile %in% c("red_only", "red_yellow"))
cat("Prediction reference year ends in", prediction_fy, "\n")

# Select nonconstant numeric columns and fit preprocessing using only the current training rows.
prepare_numeric <- function(data, train, scale = FALSE) {
  available <- vapply(data[train, , drop = FALSE], function(x) {
    length(unique(x[is.finite(x)])) > 1L
  }, logical(1))
  data <- data[, available, drop = FALSE]
  for (name in names(data)) {
    column <- data[[name]]
    fill <- median(column[train], na.rm = TRUE)
    column[!is.finite(column)] <- fill
    if (scale) column <- (column - mean(column[train])) / sd(column[train])
    data[[name]] <- column
  }
  data
}

# A state's class frequencies supply the categorical baseline. Unseen states use all training councils.
bin_models <- function(train) {
  train <- train[labelled[train]]
  frequency <- function(ids) prop.table(table(factor(system[ids], levels = bin_types)))
  overall <- as.numeric(frequency(train))
  by_state <- lapply(split(train, state[train]), frequency)
  baseline <- t(vapply(state, function(region) {
    if (region %in% names(by_state)) as.numeric(by_state[[region]]) else overall
  }, numeric(length(bin_types))))
  colnames(baseline) <- bin_types
  features <- prepare_numeric(census, train)
  features$State <- factor(state, levels = unique(state[train]))
  features$bin <- factor(system, levels = intersect(bin_types, system[train]))
  tree <- rpart(bin ~ ., data = features[train, ], method = "class",
                control = rpart.control(maxdepth = 3, minbucket = 12, cp = 0.005, xval = 0))
  estimated <- predict(tree, features, type = "prob")
  probabilities <- matrix(0, nrow = nrow(features), ncol = length(bin_types),
                          dimnames = list(NULL, bin_types))
  probabilities[, colnames(estimated)] <- estimated
  list(tree = tree, probabilities = probabilities, baseline = baseline)
}

# Build reproducible folds balanced within states, or hold out whole states.
validation_folds <- function(ids, mode, k = 10L) {
  regions <- split(ids, state[ids])
  if (mode == "State holdout") return(regions)
  fold <- integer(length(ids))
  for (members in regions) {
    assignment <- rep(sample.int(k), length.out = length(members))
    fold[match(members, ids)] <- assignment[sample.int(length(assignment))]
  }
  split(ids, fold)
}

balanced_accuracy <- function(actual, prediction) {
  mean(vapply(bin_types, function(bin) mean(prediction[actual == bin] == bin), numeric(1)))
}

best_bin <- function(probability) bin_types[max.col(probability, ties.method = "first")]
modes <- c("State holdout", "10-fold")
folds <- setNames(lapply(modes, function(mode) validation_folds(rows, mode)), modes)

# Evaluate the tree and the state-majority baseline on held-out councils.
class_validation <- setNames(lapply(modes, function(mode) {
  results <- lapply(folds[[mode]], function(holdout) {
    test <- holdout[labelled[holdout]]
    if (!length(test)) return(NULL)
    model <- bin_models(setdiff(rows, holdout))
    data.frame(actual = system[test], tree = best_bin(model$probabilities[test, , drop = FALSE]),
               baseline = best_bin(model$baseline[test, , drop = FALSE]))
  })
  do.call(rbind, results)
}), modes)
class_scores <- do.call(rbind, lapply(modes, function(mode) {
  result <- class_validation[[mode]]
  data.frame(validation = mode, tree = balanced_accuracy(result$actual, result$tree),
             baseline = balanced_accuracy(result$actual, result$baseline))
}))
use_tree <- all(class_scores$tree > class_scores$baseline)
print(class_scores, row.names = FALSE, digits = 3)
other_scores <- do.call(rbind, lapply(modes, function(mode) {
  result <- class_validation[[mode]]
  data.frame(validation = mode, observed_other = sum(result$actual == "Other"),
             predicted_other = sum(result$tree == "Other"),
             correct_other = sum(result$actual == "Other" & result$tree == "Other"))
}))
print(other_scores, row.names = FALSE)

# Fit fold-specific waste predictors and assign confident tree classifications to their donor group.
prepare_waste <- function(train) {
  donors <- train[has_waste[train]]
  numeric <- prepare_numeric(cbind(census, years_since_rollout), donors, scale = TRUE)
  tree_probs <- bin_models(train)$probabilities
  system_weights <- outer(system, bin_types, `==`) * 1
  colnames(system_weights) <- bin_types
  system_weights[unknown, bin_types] <- tree_probs[unknown, bin_types, drop = FALSE]
  classified <- unknown & apply(tree_probs, 1, max) >= confidence_cutoff
  chosen_system <- best_bin(tree_probs[classified, , drop = FALSE])
  system_weights[classified, bin_types] <- outer(chosen_system, bin_types, `==`)
  list(donors = donors, numeric = as.matrix(numeric), system_weights = system_weights)
}

# Average compositions using inverse distance. Exact matches receive all the weight.
neighbour_average <- function(ids, distance, k) {
  selected <- seq_len(min(k, length(ids)))
  values <- distance[selected]
  if (any(values == 0)) {
    weights <- as.numeric(values == 0)
  } else {
    weights <- 1 / values
  }
  list(shares = colSums(composition[ids[selected], , drop = FALSE] * weights) / sum(weights),
       distance = mean(values))
}

# Compare only donors in the same bin system and FOGO status, including for the baseline.
predict_waste <- function(model, test, k, baseline = FALSE) {
  prediction <- matrix(NA_real_, nrow = length(test), ncol = 3, dimnames = list(NULL, waste_columns))
  distances <- rep(NA_real_, length(test))
  for (i in seq_along(test)) {
    row <- test[i]
    if (red_only[row]) {
      prediction[i, ] <- c(0, 100, 0)
      next
    }
    eligible <- model$donors[fogo_in_place[model$donors] == fogo_in_place[row]]
    streams <- available_streams[row, ]
    if (!is.na(service_profile[row])) {
      # Exclude donors with zero recorded collection for a stream the council provides.
      matching <- rowSums(composition[eligible, streams, drop = FALSE] > 0) == sum(streams)
      eligible <- eligible[matching]
    }
    weights <- model$system_weights[row, ]
    # For uncertain systems, blend only groups with observed donors at this FOGO status.
    if (unknown[row] && sum(weights > 0) > 1L) {
      weights[!names(weights) %in% system[eligible]] <- 0
      if (!sum(weights)) next
      weights <- weights / sum(weights)
    }
    result <- lapply(names(weights)[weights > 0], function(bin) {
      # Unknown donors have no observed system and cannot qualify for either pool.
      ids <- if (fogo_only_override[row]) eligible else eligible[system[eligible] == bin]
      if (!length(ids)) return(NULL)
      if (baseline) {
        in_state <- ids[state[ids] == state[row]]
        if (length(in_state)) ids <- in_state
        profile <- apply(composition[ids, , drop = FALSE], 2, median)
        return(list(shares = 100 * profile / sum(profile), distance = NA_real_))
      }

      numeric_gap <- sweep(model$numeric[ids, , drop = FALSE], 2, model$numeric[row, ], "-")
      distance <- sqrt(rowSums(numeric_gap^2) + 9 * (state[ids] != state[row]))
      ordered <- order(distance)
      neighbour_average(ids[ordered], distance[ordered], k)
    })
    if (any(vapply(result, is.null, logical(1)))) next
    active <- weights[weights > 0]
    share <- colSums(do.call(rbind, lapply(result, `[[`, "shares")) * active)
    share[!streams] <- 0
    prediction[i, ] <- 100 * share / sum(share)
    distances[i] <- sum(vapply(result, `[[`, numeric(1), "distance") * active)
  }
  list(shares = prediction, distance = distances)
}

# Tune k within each outer training split, never using its outer validation rows.
tune_k <- function(train) {
  inner <- validation_folds(train, "10-fold", k = 5L)
  errors <- lapply(inner, function(holdout) {
    test <- holdout[has_waste[holdout] & !red_only[holdout]]
    if (!length(test)) return(rep(0, length(neighbour_counts)))
    model <- prepare_waste(setdiff(train, holdout))
    vapply(neighbour_counts, function(k) {
      sum(abs(predict_waste(model, test, k)$shares - shares[test, ]), na.rm = TRUE)
    }, numeric(1))
  })
  neighbour_counts[which.min(Reduce(`+`, errors))]
}

# Retain held-out errors for both validation scores and waste-share uncertainty ranges.
waste_validation <- setNames(lapply(modes, function(mode) {
  errors <- lapply(folds[[mode]], function(holdout) {
    # A share fixed directly by the service profile is not a model prediction.
    test <- holdout[has_waste[holdout] & !red_only[holdout]]
    if (!length(test)) return(NULL)
    train <- setdiff(rows, holdout)
    k <- tune_k(train)
    model <- prepare_waste(train)
    list(knn = abs(predict_waste(model, test, k)$shares - shares[test, ]),
         baseline = abs(predict_waste(model, test, k, baseline = TRUE)$shares - shares[test, ]))
  })
  errors <- Filter(Negate(is.null), errors)
  list(knn = do.call(rbind, lapply(errors, `[[`, "knn")),
       baseline = do.call(rbind, lapply(errors, `[[`, "baseline")))
}), modes)
waste_scores <- do.call(rbind, lapply(modes, function(mode) {
  errors <- waste_validation[[mode]]
  scored <- complete.cases(errors$knn, errors$baseline)
  data.frame(validation = mode, bin = c("Yellow", "Red", "Green"),
             councils_scored = sum(scored), councils_total = length(scored),
             knn = colMeans(errors$knn[scored, , drop = FALSE]),
             baseline = colMeans(errors$baseline[scored, , drop = FALSE]))
}))
use_knn <- all(with(waste_scores, tapply(knn - baseline, validation, mean)) < 0)
print(waste_scores, row.names = FALSE, digits = 3)
cat("Bin-system fill:", if (use_tree) "decision tree" else "state-majority baseline", "\n")
cat("Waste-share fill:", if (use_knn) "kNN" else "state/system median baseline", "\n")

# Fill every Unknown label and retain the confidence cutoff as a diagnostic.
output <- input
classifier <- bin_models(rows)
print(classifier$tree)
probability <- if (use_tree) classifier$probabilities else classifier$baseline
confidence <- apply(probability, 1, max)
low_confidence <- unknown & confidence < confidence_cutoff
output[["Previous bin type"]][unknown] <- best_bin(probability)[unknown]
output[["Previous bin type"]][service_reclassified] <- system[service_reclassified]
output$bin_type_model_probability <- NA_real_
output$bin_type_model_probability[unknown] <- round(confidence[unknown], 4)
output$bin_type_other_probability <- NA_real_
output$bin_type_other_probability[unknown] <- round(probability[unknown, "Other"], 4)
output$bin_type_confidence <- ifelse(!unknown, "observed",
                                    ifelse(low_confidence, "low_confidence", "meets_cutoff"))
output$bin_type_confidence[service_reclassified] <- "service_verified"
output$kerbside_service_profile <- service_profile
cat(sum(service_reclassified), "bin types corrected using documented red-only services\n")
cat("Filled previous bin systems below the confidence cutoff\n")
print(output[low_confidence, c("Council", "State", "Previous bin type", "bin_type_model_probability"),
             drop = FALSE], row.names = FALSE)
cat("New bin type assignments\n")
print(table(factor(output[["Previous bin type"]][unknown], levels = bin_types)))

# Fit to all available observations and flag the furthest estimates by neighbour distance.
k <- tune_k(rows)
cat("Selected k:", k, "\n")
model <- prepare_waste(rows)
missing <- which(!has_waste)
nearest <- predict_waste(model, missing, k)
estimates <- if (use_knn) nearest$shares else predict_waste(model, missing, k, baseline = TRUE)$shares
fillable <- complete.cases(estimates)
fill_rows <- missing[fillable]
filled <- estimates[fillable, , drop = FALSE]
stopifnot(all(is.finite(filled)), all(abs(rowSums(filled) - 100) < 1e-7))
distances <- nearest$distance[fillable]
modelled <- which(is.finite(distances))
far <- modelled[order(distances[modelled], decreasing = TRUE)][seq_len(ceiling(0.1 * length(modelled)))]
output$waste_confidence <- ifelse(has_waste, "observed", "no_matching_donors")
output$waste_confidence[fill_rows] <- "within_reference_distance"
output$waste_confidence[fill_rows[far]] <- "far_from_data"
output$waste_confidence[fill_rows[red_only[fill_rows]]] <- "service_defined"
output$waste_mean_neighbour_distance <- NA_real_
output$waste_mean_neighbour_distance[fill_rows] <- round(distances, 3)
cat("Furthest from waste training data\n")
print(data.frame(input[fill_rows[far], c("Council", "State")],
                 mean_neighbour_distance = round(distances[far], 2)), row.names = FALSE)
if (any(!fillable)) {
  cat("No waste estimates for councils without a matching donor group\n")
  print(output[missing[!fillable], c("Council", "State", "Previous bin type")], row.names = FALSE)
}

# Allocate rounding remainders so each filled composition sums to exactly 100.0%.
round_share <- function(values) {
  tenths <- 1000 * values / sum(values)
  base <- floor(tenths)
  add <- order(tenths - base, decreasing = TRUE)[seq_len(1000 - sum(base))]
  base[add] <- base[add] + 1L
  stopifnot(sum(base) == 1000)
  sprintf("%.1f%%", base / 10)
}
output[fill_rows, waste_columns] <- t(vapply(seq_along(fill_rows), function(i) {
  round_share(filled[i, ])
}, character(3)))

# Use the 90th percentile of state-holdout absolute errors as a margin for each bin.
# These empirical ranges describe individual shares and do not have joint coverage.
state_errors <- waste_validation[["State holdout"]]
selected_errors <- if (use_knn) state_errors$knn else state_errors$baseline
error_margin <- apply(selected_errors, 2, quantile, probs = waste_interval_level, na.rm = TRUE)
cat("90% state-holdout error margins (percentage points)\n")
print(round(error_margin, 2))
centres <- as.matrix(as.data.frame(lapply(output[fill_rows, waste_columns, drop = FALSE], function(x) {
  as.numeric(sub("%$", "", x))
})))
for (bin in seq_along(waste_columns)) {
  prefix <- paste0(c("yellow", "red", "green")[bin], "_share_90")
  lower <- upper <- rep(NA_real_, nrow(input))
  lower[fill_rows] <- pmax(0, floor((centres[, bin] - error_margin[bin]) * 10) / 10)
  upper[fill_rows] <- pmin(100, ceiling((centres[, bin] + error_margin[bin]) * 10) / 10)
  fixed <- red_only[fill_rows] | !available_streams[fill_rows, bin]
  lower[fill_rows[fixed]] <- upper[fill_rows[fixed]] <- centres[fixed, bin]
  output[[paste0(prefix, "_lower_pct")]] <- lower
  output[[paste0(prefix, "_upper_pct")]] <- upper
}

# Verify that original fields only changed where imputation was permitted.
permitted <- matrix(FALSE, nrow(input), ncol(input), dimnames = list(NULL, names(input)))
permitted[unknown, "Previous bin type"] <- TRUE
permitted[service_reclassified, "Previous bin type"] <- TRUE
permitted[fill_rows, waste_columns] <- TRUE
stopifnot(nrow(output) == nrow(input), identical(head(names(output), ncol(input)), names(input)),
          identical(as.matrix(output[names(input)])[!permitted], as.matrix(input)[!permitted]),
          all(output[["Previous bin type"]][unknown] %in% bin_types),
          all(output[["Previous bin type"]][red_only & !fogo_in_place] == "Other"))
write.csv(output, output_file, row.names = FALSE, na = "", fileEncoding = "UTF-8")
cat("Wrote", output_file, "with", sum(unknown), "filled labels and", length(fill_rows), "filled waste profiles\n")

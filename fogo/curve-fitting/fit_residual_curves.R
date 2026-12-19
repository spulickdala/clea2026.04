# Fit residual (red-bin) share against years since FOGO rollout.
# From the folder containing this script and the CSV, run in the R console:
#   source("fit_residual_curves.R")
#   results$summary
#   head(results$predictions)
#   stress$pre_trends
#   stress$rollout
#   stress$placebos
#   annual_reductions
# The Excel export uses openxlsx (install.packages("openxlsx") if needed).
# To change the settings, edit the call at the bottom.

residual_curve <- function(year, after_pct, drop_pct, midpoint_year, transition_scale) {
  after_pct + drop_pct * plogis((midpoint_year - year) / transition_scale)
}

read_residual_data <- function(csv_file) {
  if (!file.exists(csv_file)) {
    stop("Cannot find ", csv_file, ". Set csv_file to the path to the curve CSV.")
  }

  # The workbook export has two lines above the column headers.
  raw <- read.csv(csv_file, skip = 2, check.names = FALSE, fileEncoding = "UTF-8-BOM")
  required_columns <- c("LGA", "State", "Previous bin state", "Years since rollout",
                        "Residual / red bin (%)")
  missing_columns <- setdiff(required_columns, names(raw))
  if (length(missing_columns)) {
    stop("Missing CSV columns: ", paste(missing_columns, collapse = ", "))
  }
  waste_fy <- raw[["Waste volumes year (FY ending)"]]
  if (is.null(waste_fy)) waste_fy <- rep(NA_real_, nrow(raw))

  observations <- data.frame(
    council = trimws(raw[["LGA"]]),
    state = trimws(raw[["State"]]),
    previous_bin = trimws(raw[["Previous bin state"]]),
    year = suppressWarnings(as.numeric(raw[["Years since rollout"]])),
    waste_fy = suppressWarnings(as.numeric(waste_fy)),
    residual_pct = suppressWarnings(as.numeric(sub("%$", "", trimws(raw[["Residual / red bin (%)"]]))))
  )
  valid <- with(observations, !is.na(council) & nzchar(council) &
                  !is.na(previous_bin) & nzchar(previous_bin) & is.finite(year) &
                  is.finite(residual_pct) & residual_pct >= 0 & residual_pct <= 100)
  if (any(!valid)) message(sum(!valid), " rows omitted because required values were missing or invalid.")
  observations[valid, ]
}

predict_pooled_residual_curve <- function(year, parameters, transition_scale) {
  after_pct <- parameters[1]
  drop_pct <- (100 - after_pct) * parameters[2]
  residual_curve(year, after_pct, drop_pct, parameters[3], transition_scale)
}

fit_pooled_residual_curve <- function(data, transition_scale) {
  before <- data$year < 0
  after <- data$year > 0
  if (length(unique(data$year[before])) < 2 || length(unique(data$year[after])) < 2) {
    return(NULL)
  }

  # The drop is a fraction of the available headroom below 100%.
  objective <- function(parameters) {
    fitted <- predict_pooled_residual_curve(data$year, parameters, transition_scale)
    mean((data$residual_pct - fitted)^2)
  }
  initial_after <- mean(data$residual_pct[after])
  initial_before <- mean(data$residual_pct[before])
  initial_drop_fraction <- max(0.05, (initial_before - initial_after) / max(1, 100 - initial_after))
  attempts <- lapply(c(-1, 0, 1), function(initial_midpoint) {
    optim(c(initial_after, initial_drop_fraction, initial_midpoint), objective,
          method = "L-BFGS-B", lower = c(0, 0, min(data$year)),
          upper = c(100, 1, max(data$year)), control = list(parscale = c(20, 0.2, 1)))
  })
  converged <- Filter(function(attempt) attempt$convergence == 0, attempts)
  if (!length(converged)) return(NULL)
  converged[[which.min(vapply(converged, function(attempt) attempt$value, numeric(1)))]]
}

fit_residual_curves <- function(csv_file = "rolled_out_councils.csv",
                                year_window = c(-5, 10),
                                transition_scale = 0.5) {
  if (length(year_window) != 2 || any(!is.finite(year_window)) ||
      year_window[1] >= 0 || year_window[2] <= 0) {
    stop("year_window must contain a negative and a positive year, in that order.")
  }
  if (length(transition_scale) != 1 || !is.finite(transition_scale) ||
      transition_scale <= 0) {
    stop("transition_scale must be one positive number of years.")
  }
  observations <- read_residual_data(csv_file)
  groups <- split(observations, observations$previous_bin)
  if (!length(groups)) stop("The CSV has no valid observations.")

  fit_group <- function(group) {
    bin <- group$previous_bin[1]
    data <- subset(group, year >= year_window[1] & year <= year_window[2])
    before <- data$year < 0
    after <- data$year > 0
    summary <- data.frame(
      previous_bin = bin, observations = nrow(data),
      councils = nrow(unique(data[c("state", "council")])),
      before = sum(before), rollout_year = sum(data$year == 0), after = sum(after),
      before_pct = NA_real_, after_pct = NA_real_, drop_pp = NA_real_,
      midpoint_year = NA_real_, rmse_pp = NA_real_, status = "Fitted"
    )
    if (tolower(bin) == "unknown") {
      summary$status <- "Previous bin type unknown"
      return(list(summary = summary))
    }
    if (summary$councils < 2 || length(unique(data$year[before])) < 2 ||
        length(unique(data$year[after])) < 2) {
      summary$status <- "Need multiple councils and two distinct years on each side"
      return(list(summary = summary))
    }

    # One observation per council-year, with equal weight in the least squares fit.
    # Fix the transition scale because annual data poorly resolve sub-year changes.
    fit <- fit_pooled_residual_curve(data, transition_scale)
    if (is.null(fit)) {
      summary$status <- "Fit did not converge"
      return(list(summary = summary))
    }
    summary$after_pct <- fit$par[1]
    summary$drop_pp <- (100 - fit$par[1]) * fit$par[2]
    summary$before_pct <- summary$after_pct + summary$drop_pp
    summary$midpoint_year <- fit$par[3]
    summary$rmse_pp <- sqrt(fit$value)
    if (summary$drop_pp < 0.001) {
      summary$status <- "Flat fit"
      summary$midpoint_year <- NA_real_
    }

    years <- seq(min(data$year), max(data$year), length.out = 201)
    predictions <- data.frame(previous_bin = bin, year = years,
                              fitted_pct = predict_pooled_residual_curve(years, fit$par, transition_scale))
    list(summary = summary, observations = data, predictions = predictions)
  }

  fits <- lapply(groups, fit_group)
  list(summary = do.call(rbind, lapply(fits, `[[`, "summary")),
       observations = do.call(rbind, lapply(fits, `[[`, "observations")),
       predictions = do.call(rbind, lapply(fits, `[[`, "predictions")),
       transition_scale = transition_scale)
}

bootstrap_curve_band <- function(council_id, predict_sample, repetitions) {
  if (length(repetitions) != 1 || !is.finite(repetitions) ||
      repetitions < 2 || repetitions != floor(repetitions)) {
    stop("bootstrap_reps must be a whole number of at least 2.")
  }
  councils <- split(seq_along(council_id), council_id, drop = TRUE)
  n_councils <- length(councils)
  if (n_councils < 3) return(NULL)

  # Keep the plots reproducible without changing the console's random state.
  old_seed <- get0(".Random.seed", envir = .GlobalEnv, inherits = FALSE)
  on.exit(if (is.null(old_seed)) rm(".Random.seed", envir = .GlobalEnv)
          else assign(".Random.seed", old_seed, envir = .GlobalEnv))
  set.seed(2026)

  draws <- replicate(repetitions, {
    sampled_councils <- sample.int(n_councils, n_councils, replace = TRUE)
    predict_sample(councils[sampled_councils])
  })
  good <- colSums(!is.finite(draws)) == 0
  if (sum(good) < 0.9 * repetitions) {
    warning("Too few bootstrap refits succeeded to draw confidence bands.", call. = FALSE)
    return(NULL)
  }
  # Quantiles at each plotted year give pointwise intervals for the fitted mean.
  apply(draws[, good, drop = FALSE], 1, quantile, probs = c(0.025, 0.975))
}

draw_curve_band <- function(year, band, colour) {
  if (is.null(band)) return(invisible(NULL))
  polygon(c(year, rev(year)), c(band[1, ], rev(band[2, ])),
          border = NA, col = adjustcolor(colour, alpha.f = 0.19))
}

draw_council_lines <- function(year, residual_pct, council_id, colour) {
  for (rows in split(seq_along(year), council_id, drop = TRUE)) {
    rows <- rows[order(year[rows])]
    lines(year[rows], residual_pct[rows], col = colour, lwd = 0.85)
  }
}

plot_residual_curves <- function(results, bootstrap_reps = 499L) {
  observations <- results$observations
  predictions <- results$predictions
  if (is.null(predictions)) {
    message("No fitted curves to plot. See results$summary for details.")
    return(invisible(NULL))
  }

  bins <- unique(predictions$previous_bin)
  colours <- setNames(hcl.colors(length(bins), "Dark 3"), bins)
  plot(observations$year, observations$residual_pct, type = "n", ylim = c(0, 100),
       xlab = "Years since FOGO rollout", ylab = "Residual share of waste (%)",
       main = "Residual waste by previous bin type")
  for (bin in bins) {
    data <- observations[observations$previous_bin == bin, ]
    curve <- predictions[predictions$previous_bin == bin, ]
    scale <- results$transition_scale
    band <- bootstrap_curve_band(interaction(data$state, data$council), function(councils) {
      fit <- fit_pooled_residual_curve(data[unlist(councils, use.names = FALSE), ], scale)
      if (is.null(fit)) return(rep(NA_real_, nrow(curve)))
      predict_pooled_residual_curve(curve$year, fit$par, scale)
    }, bootstrap_reps)
    draw_curve_band(curve$year, band, colours[bin])
  }
  abline(v = 0, col = "grey50", lty = 2)
  for (bin in bins) {
    data <- observations[observations$previous_bin == bin, ]
    draw_council_lines(data$year, data$residual_pct, interaction(data$state, data$council),
                       adjustcolor(colours[bin], alpha.f = 0.14))
  }
  points(observations$year, observations$residual_pct, pch = 16, cex = 0.6,
         col = adjustcolor(colours[observations$previous_bin], alpha.f = 0.22))
  for (bin in bins) {
    curve <- predictions[predictions$previous_bin == bin, ]
    lines(curve$year, curve$fitted_pct, col = colours[bin], lwd = 3)
  }
  legend("topright", legend = bins, col = colours[bins], lwd = 3, bty = "n",
         title = "Fitted curves with 95% bands")
  invisible(results)
}

stress_test_residual_curves <- function(csv_file = "rolled_out_councils.csv",
                                        include_historical_fits = FALSE,
                                        last_year = 10L) {
  data <- read_residual_data(csv_file)
  data$council_id <- interaction(data$state, data$council, drop = TRUE)
  data <- subset(data, !is.na(council_id) & tolower(previous_bin) != "unknown")
  groups <- split(data, data$previous_bin)

  # Keep the same councils on both sides, with two distinct years per side.
  councils_on_both_sides <- function(data, midpoint) {
    years <- split(data$year, data$council_id, drop = TRUE)
    eligible <- vapply(years, function(year) {
      length(unique(year[year < midpoint])) >= 2 &&
        length(unique(year[year > midpoint])) >= 2
    }, logical(1))
    droplevels(data[data$council_id %in% names(years)[eligible], ])
  }

  model_data <- function(data, midpoint, scale) {
    time <- data$year - midpoint
    transform(data, pre_year = pmin(time, 0), post_year = pmax(time, 0),
              transition = plogis(time / scale))
  }

  # The logistic term goes from zero to one. Its coefficient measures the
  # change in percentage points over and above the fitted slopes.
  fit_segmented <- function(data) {
    lm(residual_pct ~ council_id + pre_year + post_year + transition, data)
  }

  # Earlier observations may span council policy changes absent from the CSV.
  # Use the last five pre-rollout years for the primary fit and three as a check.
  pre_periods <- list(c(-25, -16), c(-15, -6), c(-25, -6), c(-5, -1))
  settings <- data.frame(from = c(-5, -3, -5, -5, -5),
                         scale = c(0.5, 0.5, 0.25, 1, 0.5),
                         omit_year_zero = c(FALSE, FALSE, FALSE, FALSE, TRUE))
  if (include_historical_fits) {
    settings <- rbind(settings, data.frame(from = c(-10, -20), scale = 0.5,
                                           omit_year_zero = FALSE))
  }
  fit_group <- function(group) {
    bin <- group$previous_bin[1]
    pre_trends <- lapply(pre_periods, function(period) {
      pre <- subset(group, year >= period[1] & year <= period[2])
      years <- split(pre$year, pre$council_id, drop = TRUE)
      repeats <- vapply(years, function(year) length(unique(year)) >= 2, logical(1))
      pre <- droplevels(pre[pre$council_id %in% names(years)[repeats], ])
      if (nlevels(pre$council_id) < 2) return(NULL)
      data.frame(previous_bin = bin, from = period[1], to = period[2],
                 councils = nlevels(pre$council_id), observations = nrow(pre),
                 vic_pct = 100 * mean(pre$state == "VIC"),
                 pooled_pp_per_year = coef(lm(residual_pct ~ year, pre))[["year"]],
                 within_pp_per_year = coef(lm(residual_pct ~ council_id + year, pre))[["year"]])
    })

    rollout <- lapply(seq_len(nrow(settings)), function(i) {
      setting <- settings[i, ]
      sample <- subset(group, year >= setting$from & year <= last_year)
      if (setting$omit_year_zero) sample <- subset(sample, year != 0)
      sample <- councils_on_both_sides(sample, midpoint = 0)
      if (nlevels(sample$council_id) < 2) return(NULL)
      sample <- model_data(sample, midpoint = 0, scale = setting$scale)

      flat <- lm(residual_pct ~ council_id + transition, sample)
      segmented <- fit_segmented(sample)
      calendar_drop <- NA_real_
      if (all(is.finite(sample$waste_fy)) && length(unique(sample$waste_fy)) > 1) {
        # With council and FY effects, event time is collinear with those
        # effects. Only the change in slope after rollout is estimable here.
        calendar <- lm(residual_pct ~ council_id + factor(waste_fy) + post_year + transition,
                       sample)
        calendar_drop <- -coef(calendar)[["transition"]]
      }
      row <- data.frame(previous_bin = bin, setting, to = last_year,
                        councils = nlevels(sample$council_id), observations = nrow(sample),
                        flat_drop_pp = -coef(flat)[["transition"]],
                        segmented_drop_pp = -coef(segmented)[["transition"]],
                        fy_adjusted_drop_pp = calendar_drop,
                        pre_pp_per_year = coef(segmented)[["pre_year"]],
                        post_pp_per_year = coef(segmented)[["post_year"]])
      list(summary = row, data = sample, flat = flat, segmented = segmented)
    })

    # Apply the segmented model to fake rollout dates using only pre-FOGO data.
    placebos <- lapply(c(-15, -10, -5), function(fake_year) {
      sample <- subset(group, year < 0 & abs(year - fake_year) <= 4)
      sample <- councils_on_both_sides(sample, midpoint = fake_year)
      if (nlevels(sample$council_id) < 2) return(NULL)
      sample <- model_data(sample, midpoint = fake_year, scale = 0.5)
      data.frame(previous_bin = bin, fake_rollout_year = fake_year,
                 councils = nlevels(sample$council_id), observations = nrow(sample),
                 apparent_drop_pp = -coef(fit_segmented(sample))[["transition"]])
    })

    list(pre_trends = do.call(rbind, pre_trends),
         rollout = do.call(rbind, lapply(rollout, `[[`, "summary")),
         placebos = do.call(rbind, placebos), primary_fit = rollout[[1]])
  }

  fits <- lapply(groups, fit_group)
  list(pre_trends = do.call(rbind, lapply(fits, `[[`, "pre_trends")),
       rollout = do.call(rbind, lapply(fits, `[[`, "rollout")),
       placebos = do.call(rbind, lapply(fits, `[[`, "placebos")),
       primary_fits = Filter(Negate(is.null), lapply(fits, `[[`, "primary_fit")))
}

annual_residual_reductions <- function(stress) {
  fits <- stress$primary_fits
  year <- -5:10

  reduction <- function(bin) {
    fit <- fits[[bin]]
    if (is.null(fit)) return(rep(NA_real_, length(year)))
    # Evaluate the flat-tailed curve one year apart, including year -6
    # for the first row. The council's baseline cancels in the difference.
    scale <- fit$summary$scale
    fit$summary$flat_drop_pp * (plogis(year / scale) - plogis((year - 1) / scale))
  }

  data.frame(year = year,
             two_bin_pp_reduction = reduction("2-bin"),
             go_plus_two_bin_pp_reduction = reduction("GO + 2-bin"))
}

residual_stress_series <- function(fit, bootstrap_reps = 499L, curve_points = 301L) {
  data <- fit$data
  year <- seq(min(data$year), max(data$year), length.out = curve_points)
  reference <- data.frame(year = year, pre_year = pmin(year, 0), post_year = pmax(year, 0),
                          transition = plogis(year / fit$summary$scale))
  # Use the average council baseline so that each council has equal weight
  # in the plotted curve, even when they contribute different numbers of years.
  project <- function(model, sample) {
    time_terms <- setdiff(attr(terms(model), "term.labels"), "council_id")
    slopes <- coef(model)[time_terms]
    time_effect <- as.vector(as.matrix(sample[time_terms]) %*% slopes)
    council_level <- tapply(fitted(model) - time_effect, sample$council_id, mean)
    predictions <- mean(council_level) + as.vector(as.matrix(reference[time_terms]) %*% slopes)
    list(predictions = predictions, council_level = council_level)
  }
  flat <- project(fit$flat, data)
  segmented <- project(fit$segmented, data)
  council_level <- segmented$council_level
  adjusted <- data$residual_pct - council_level[data$council_id] + mean(council_level)
  annual <- aggregate(adjusted, list(year = data$year), mean)
  names(annual)[2] <- "adjusted_pct"
  bands <- bootstrap_curve_band(data$council_id, function(councils) {
    sample <- data[unlist(councils, use.names = FALSE), ]
    # Repeated draws of a council each count once in the bootstrap average.
    sample$council_id <- factor(rep(seq_along(councils), lengths(councils)))
    flat_refit <- lm(formula(fit$flat), sample)
    segmented_refit <- lm(formula(fit$segmented), sample)
    c(project(flat_refit, sample)$predictions,
      project(segmented_refit, sample)$predictions)
  }, bootstrap_reps)
  flat_band <- segmented_band <- NULL
  if (!is.null(bands)) {
    flat_band <- bands[, seq_along(year)]
    segmented_band <- bands[, length(year) + seq_along(year)]
  }
  list(observations = data, adjusted = adjusted, annual = annual, year = year,
       flat_pct = flat$predictions, segmented_pct = segmented$predictions,
       flat_band = flat_band, segmented_band = segmented_band)
}

write_residual_curve_workbook <- function(series, file = "residual_curve_data_compact.xlsx") {
  if (!requireNamespace("openxlsx", quietly = TRUE)) {
    stop('Install openxlsx with install.packages("openxlsx") to export the curve workbook.')
  }
  bins <- c("2-bin", "GO + 2-bin")
  if (!all(bins %in% names(series))) stop("A fitted curve is required for both workbook sheets.")

  workbook <- openxlsx::createWorkbook()
  title_style <- openxlsx::createStyle(fontSize = 15, textDecoration = "bold")
  section_style <- openxlsx::createStyle(textDecoration = "bold", fontColour = "#24465B")
  percent_style <- openxlsx::createStyle(numFmt = "0.00%")
  curve_year_style <- openxlsx::createStyle(numFmt = "0.00")
  header_row <- 6L

  for (bin in bins) {
    group <- series[[bin]]
    if (is.null(group$flat_band)) stop("No flat-tailed confidence band available for ", bin, ".")
    markers <- data.frame("Year since rollout" = group$annual$year,
                          "Adjusted annual mean" = group$annual$adjusted_pct / 100,
                          check.names = FALSE)
    curve <- data.frame("Year since rollout" = group$year,
                        "Flat-tailed fit" = group$flat_pct / 100,
                        "95% lower bound" = group$flat_band[1, ] / 100,
                        "95% upper bound" = group$flat_band[2, ] / 100,
                        check.names = FALSE)
    data <- group$observations
    councils <- data.frame("Council" = data$council, "State" = data$state,
                           "Year since rollout" = data$year,
                           "Observed share" = data$residual_pct / 100,
                           "Adjusted share" = group$adjusted / 100,
                           check.names = FALSE)
    councils <- councils[order(data$state, data$council, data$year), ]

    openxlsx::addWorksheet(workbook, bin, gridLines = FALSE)
    title <- sprintf("%s residual waste share (%d councils)", bin, nlevels(data$council_id))
    openxlsx::writeData(workbook, bin, title, colNames = FALSE)
    openxlsx::addStyle(workbook, bin, title_style, rows = 1, cols = 1)
    openxlsx::setRowHeights(workbook, bin, rows = 1, heights = 22)
    period <- sprintf("Years %+d through %+d. Year 0 is the rollout financial year.",
                      min(data$year), max(data$year))
    openxlsx::writeData(workbook, bin, period, startRow = 2, colNames = FALSE)
    openxlsx::writeData(workbook, bin, "Markers average the adjusted council shares for each year.",
                        startRow = 4, colNames = FALSE)
    openxlsx::writeData(workbook, bin,
                        "Pointwise 95% confidence bounds use whole-council bootstrap resampling.",
                        startRow = 3, colNames = FALSE)
    openxlsx::writeData(workbook, bin, "Annual markers", startRow = 5, colNames = FALSE)
    openxlsx::writeData(workbook, bin, "Flat-tailed fit and confidence band",
                        startCol = 4, startRow = 5, colNames = FALSE)
    openxlsx::writeData(workbook, bin, "Council-year observations",
                        startCol = 9, startRow = 5, colNames = FALSE)
    openxlsx::addStyle(workbook, bin, section_style, rows = 5, cols = c(1, 4, 9), gridExpand = TRUE)
    openxlsx::writeDataTable(workbook, bin, markers, startRow = header_row,
                             tableStyle = "TableStyleMedium2", withFilter = FALSE)
    openxlsx::writeDataTable(workbook, bin, curve, startCol = 4, startRow = header_row,
                             tableStyle = "TableStyleMedium2", withFilter = FALSE)
    openxlsx::writeDataTable(workbook, bin, councils, startCol = 9, startRow = header_row,
                             tableStyle = "TableStyleMedium2", withFilter = TRUE)
    openxlsx::addStyle(workbook, bin, percent_style, rows = header_row + seq_len(nrow(councils)),
                        cols = 12:13, gridExpand = TRUE)
    openxlsx::addStyle(workbook, bin, percent_style, rows = header_row + seq_len(nrow(markers)), cols = 2)
    openxlsx::addStyle(workbook, bin, percent_style, rows = header_row + seq_len(nrow(curve)),
                        cols = 5:7, gridExpand = TRUE)
    openxlsx::addStyle(workbook, bin, curve_year_style, rows = header_row + seq_len(nrow(curve)), cols = 4)
    openxlsx::setColWidths(workbook, bin, cols = 1:13,
                           widths = c(21, 24, 3, 21, 18, 19, 19, 3, 26, 10, 21, 19, 19))
    openxlsx::freezePane(workbook, bin, firstActiveRow = header_row + 1L)
    openxlsx::pageSetup(workbook, bin, orientation = "landscape", fitToWidth = 1, fitToHeight = 0)
  }

  # openxlsx 4.2.9 adds drawing relationships to empty sheets without creating
  # the drawing parts. Remove these unused references for workbook readers.
  workbook$worksheets_rels <- lapply(workbook$worksheets_rels, function(relationships) {
    relationships[!grepl("/relationships/(drawing|vmlDrawing)\"", relationships)]
  })
  workbook$Content_Types <- workbook$Content_Types[!grepl("/xl/drawings/", workbook$Content_Types)]
  openxlsx::saveWorkbook(workbook, file, overwrite = TRUE)
  invisible(file)
}

plot_residual_stress_test <- function(stress, bootstrap_reps = 499L,
                                      series = lapply(stress$primary_fits, residual_stress_series,
                                                      bootstrap_reps = bootstrap_reps)) {
  if (!length(series)) return(invisible(NULL))
  year_limits <- range(vapply(series, function(group) range(group$year), numeric(2)))
  old_par <- par(mfrow = c(1, length(series)), mar = c(4.3, 4.4, 3.2, 1.2))
  on.exit(par(old_par))

  for (bin in names(series)) {
    group <- series[[bin]]
    data <- group$observations
    year <- group$year
    annual <- group$annual
    plot(annual$year, annual$adjusted_pct, type = "n",
         xlab = "Years since FOGO rollout", ylab = "Residual share of waste (%)",
         xlim = year_limits, ylim = c(20, 90),
         main = paste0(bin, " (", nlevels(data$council_id), " councils)"))
    flat_colour <- "#B56027"
    segmented_colour <- "#1A6672"
    draw_curve_band(year, group$flat_band, flat_colour)
    draw_curve_band(year, group$segmented_band, segmented_colour)
    abline(v = 0, col = "grey65", lty = 3)
    council_colour <- adjustcolor("#456B80", alpha.f = 0.22)
    draw_council_lines(data$year, group$adjusted, data$council_id, council_colour)
    points(annual$year, annual$adjusted_pct, pch = 16, col = "grey35")
    lines(year, group$flat_pct, col = flat_colour, lty = 2, lwd = 2)
    lines(year, group$segmented_pct, col = segmented_colour, lwd = 2.5)
    legend("topright", c("Individual council", "Adjusted annual mean",
                         "Flat sides (95% band)", "Separate slopes (95% band)"),
           pch = c(NA, 16, NA, NA), lty = c(1, NA, 2, 1), lwd = c(0.85, NA, 2, 2.5),
           col = c(council_colour, "grey35", flat_colour, segmented_colour), bty = "n", cex = 0.83)
  }
  invisible(stress)
}

# Negative years are before rollout, zero is the rollout financial year.
# Use a window around rollout to focus the fit on the change near year zero.
# The estimated before/after values are the curve's plateaus. drop_pp is their
# difference in percentage points, and midpoint_year is when half the drop occurs.
csv_file <- "rolled_out_councils.csv"
results <- fit_residual_curves(csv_file = csv_file,
                               year_window = c(-5, 10),
                               transition_scale = 0.5)
print(results$summary, row.names = FALSE, digits = 3)
stress <- stress_test_residual_curves(csv_file)
cat("\nLocal rollout sensitivity (positive drops mean less residual waste)\n")
print(stress$rollout, row.names = FALSE, digits = 3)
cat("\nHistorical diagnostic: pre-rollout trends (percentage points per year)\n")
print(stress$pre_trends, row.names = FALSE, digits = 3)
cat("\nHistorical diagnostic: placebo rollouts using only pre-rollout observations\n")
print(stress$placebos, row.names = FALSE, digits = 3)
annual_reductions <- annual_residual_reductions(stress)
cat("\nYear-on-year drop in the flat-tailed logistic curves (percentage points)\n")
print(round(annual_reductions, 3), row.names = FALSE)
# The compact workbook refits within years -5 through +9, including both endpoints.
workbook_stress <- stress_test_residual_curves(csv_file, last_year = 9L)
workbook_series <- lapply(workbook_stress$primary_fits, residual_stress_series, curve_points = 141L)
workbook_file <- write_residual_curve_workbook(workbook_series)
cat("Wrote", workbook_file, "\n")
if (interactive()) plot_residual_stress_test(stress)

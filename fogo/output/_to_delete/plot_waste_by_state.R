# FY27-28 council waste choropleths from the Waste decomposition v2 CSV.
# Pick a state ("NSW") or a GCCSA ("Greater Sydney", "Rest of Vic.", or a code such as "1GSYD") and the
# councils inside it are drawn. Councils are assigned to the GCCSA they overlap most.
#
# Terminal (from the repo root, or use the full path to this script):
#   Rscript fogo/plot_waste_by_state.R NSW
#   Rscript fogo/plot_waste_by_state.R "Greater Sydney"
#   Rscript fogo/plot_waste_by_state.R NSW NSW.png NSW_legend.csv
#
# RStudio / R console:
#   Open this file and click Source, or run source("fogo/plot_waste_by_state.R").
#   The map for waste_state and waste_metric opens in the Plots pane.
#   show_waste_by_state("VIC")
#   show_waste_by_state("Greater Melbourne")
#   plot_waste_by_state("Greater Sydney", scale = "area")  # colour scale fitted to that GCCSA only
#   plot_waste_by_state("NSW", output = "NSW.png", legend_csv = "NSW_legend.csv")
#
# Requires ggplot2, sf and scales.
# Needs the LGA and GCCSA shapefiles in municipal-growth/data/shapefiles. Terminal runs save a transparent PNG in fogo/output/.

waste_state <- "NSW"
waste_metric <- "change"  # Relative change in residual share from FY26-27 to FY27-28.
waste_csv <- "261207 CLEA2026-04 Waste decomposition v2.csv"

waste_plot_dir <- local({
  paths <- lapply(sys.frames(), function(frame) get0("ofile", envir = frame, inherits = FALSE))
  cli <- sub("^--file=", "", grep("^--file=", commandArgs(), value = TRUE))
  script_paths <- c(rev(unlist(paths)), cli)
  candidates <- c(dirname(script_paths), getwd(), file.path(getwd(), "fogo"))
  matches <- candidates[file.exists(file.path(candidates, waste_csv))]
  if (!length(matches)) stop("Could not find ", waste_csv, ". Source the saved script from the fogo folder.")
  normalizePath(matches[1], mustWork = TRUE)
})

waste_states <- c(
  NSW = "New South Wales", VIC = "Victoria", QLD = "Queensland",
  SA = "South Australia", WA = "Western Australia", TAS = "Tasmania",
  NT = "Northern Territory", ACT = "Australian Capital Territory", OT = "Other Territories"
)

waste_metrics <- c(
  recycling = "Dry recycling share",
  residual = "Residual waste share",
  organics = "Organics share",
  change = "Relative fall in residual share vs FY26-27 (darker = bigger change)"
)

waste_shapefile_dir <- file.path(waste_plot_dir, "..", "municipal-growth", "data", "shapefiles")
waste_boundaries <- file.path(waste_shapefile_dir, "LGA_2026_AUST_SHP_GDA2020", "LGA_2026_AUST_GDA2020.shp")
waste_gccsa_boundaries <- file.path(waste_shapefile_dir, "GCCSA_2021_AUST_SHP_GDA2020", "GCCSA_2021_AUST_GDA2020.shp")

read_waste_projections <- function(csv_path) {
  csv <- read.csv(csv_path, header = FALSE, fileEncoding = "UTF-8-BOM",
                  colClasses = "character", na.strings = character())
  header <- which(csv[[2L]] == "LGA code (2025)")
  if (length(header) != 1L || header < 2L) stop("Could not locate the LGA table in ", csv_path)
  sections <- unlist(csv[header - 1L, ], use.names = FALSE)
  labels <- unlist(csv[header, ], use.names = FALSE)
  starts <- which(nzchar(sections))
  section_at_column <- c("", sections[starts])[findInterval(seq_along(labels), starts) + 1L]

  year_column <- function(section, label = "2027-28") {
    col <- which(section_at_column == section & labels == label)
    if (length(col) != 1L) stop("Expected one FY27-28 column for ", section)
    col
  }
  fields <- c(
    recycling = year_column("Dry recycling / yellow bin (%)"),
    residual = year_column("Residual / red bin (%) after transition"),
    organics = year_column("Organics / green bin (%) after transition"),
    change = year_column("Residual % change, year on year")
  )
  rows <- seq_len(nrow(csv)) > header & grepl("^[0-9]{5}$", csv[[2L]])
  data <- csv[rows, c(match(c("LGA code (2025)", "LGA name (2025)", "State"), labels), fields)]
  names(data) <- c("code", "council", "state", names(fields))
  for (field in names(fields)) {
    value <- trimws(data[[field]])
    number <- suppressWarnings(as.numeric(gsub(",", "", sub("%$", "", value))))
    if (any(nzchar(value) & !is.finite(number))) stop("Invalid value in FY27-28 ", field)
    data[[field]] <- number
  }
  # Skip empty administrative areas, but retain projections where present (e.g. ACT).
  administrative <- grepl("^Unincorp", data$council, ignore.case = TRUE)
  has_projection <- rowSums(!is.na(data[names(fields)])) > 0
  data[!administrative | has_projection, ]
}

read_gccsa <- function(shape_path) {
  gccsa <- sf::st_read(shape_path, quiet = TRUE)
  # Drop "No usual address", "Migratory" and "Outside Australia" areas: they have no geography.
  gccsa <- gccsa[!sf::st_is_empty(gccsa) &
                   !grepl("^(No usual address|Migratory|Outside)", gccsa$GCC_NAME21), ]
  sf::st_make_valid(sf::st_transform(gccsa, 3577))
}

# Assign each LGA to the GCCSA it overlaps most (a few LGAs straddle a boundary).
lga_to_gccsa <- function(lga_path, gccsa) {
  simplify <- function(x) sf::st_make_valid(sf::st_simplify(x, preserveTopology = TRUE, dTolerance = 500))
  lga <- sf::st_read(lga_path, quiet = TRUE)
  lga <- simplify(sf::st_make_valid(sf::st_transform(lga[!sf::st_is_empty(lga), ], 3577)))
  pieces <- suppressWarnings(sf::st_intersection(lga["LGA_CODE26"], simplify(gccsa)["GCC_CODE21"]))
  pieces$overlap <- as.numeric(sf::st_area(pieces))
  pieces <- sf::st_drop_geometry(pieces)
  pieces <- pieces[order(-pieces$overlap), ]
  pieces[!duplicated(pieces$LGA_CODE26), c("LGA_CODE26", "GCC_CODE21")]
}

# Resolve "NSW", "Greater Sydney", "Rest of Vic." or "1GSYD" to a state or a GCCSA.
resolve_waste_area <- function(area, gccsa) {
  key <- trimws(toupper(area))
  hit <- match(key, c(names(waste_states), toupper(waste_states)))
  if (!is.na(hit)) {
    code <- names(waste_states)[(hit - 1L) %% length(waste_states) + 1L]
    return(list(type = "state", label = unname(waste_states[code]),
                state = unname(waste_states[code]), code = code))
  }
  hit <- which(key == toupper(gccsa$GCC_NAME21) | key == toupper(gccsa$GCC_CODE21))
  if (!length(hit)) {
    stop("Choose a state (", paste(names(waste_states), collapse = ", "), ") or a GCCSA: ",
         paste(gccsa$GCC_NAME21, collapse = ", "))
  }
  list(type = "gccsa", label = gccsa$GCC_NAME21[hit], state = gccsa$STE_NAME21[hit],
       code = gccsa$GCC_CODE21[hit])
}

draw_waste_map <- function(boundaries, national, state, metric,
                           scale_note_default = "Colour scale uses the same limits across Australia.") {
  # Blues only: one sequential ramp, light = small value, dark = large value.
  blues <- c("#EAF1FA", "#C6DBEF", "#9ECAE1", "#6BAED6", "#3182BD", "#08519C", "#08306B")
  scale_note <- scale_note_default
  if (metric == "change") {
    # Residual share only falls, so plot the size of the fall: darker blue = bigger year-on-year change.
    cap <- max(1, ceiling(stats::quantile(abs(national), 0.98, na.rm = TRUE)))
    boundaries$value <- abs(boundaries[[metric]])
    limits <- c(0, cap)
    legend_labels <- function(x) ifelse(x == 0, "0%", paste0("-", x, "%"))
    if (any(abs(national) > cap, na.rm = TRUE)) {
      scale_note <- paste0("Changes larger than ", cap, "% use the darkest blue.")
    }
  } else {
    boundaries$value <- boundaries[[metric]]
    limits <- c(0, 100)
    legend_labels <- scales::label_percent(scale = 1)
  }
  missing_note <- if (anyNA(boundaries$value)) " Grey indicates no projection." else ""
  ggplot2::ggplot(boundaries) +
    ggplot2::geom_sf(ggplot2::aes(fill = value), colour = "white", linewidth = 0.15) +
    ggplot2::scale_fill_gradientn(colours = blues, limits = limits, oob = scales::squish,
                                  labels = legend_labels,
                                  na.value = "#BDBDBD", name = NULL) +
    ggplot2::coord_sf(datum = NA) +
    ggplot2::labs(title = paste(state, "| FY27-28"),
                  subtitle = unname(waste_metrics[metric]),
                  caption = paste0(scale_note, missing_note, "\nSource: CLEA2026-04 Waste decomposition v2.")) +
    ggplot2::guides(fill = ggplot2::guide_colourbar(barwidth = grid::unit(65, "mm"))) +
    ggplot2::theme_void(base_size = 11) +
    ggplot2::theme(
      plot.title.position = "plot", plot.title = ggplot2::element_text(face = "bold", size = 17),
      plot.subtitle = ggplot2::element_text(colour = "grey35", margin = ggplot2::margin(t = 4, b = 12)),
      legend.position = "bottom",
      plot.caption = ggplot2::element_text(hjust = 0, colour = "grey40",
                                          margin = ggplot2::margin(t = 8)),
      plot.background = ggplot2::element_rect(fill = "white", colour = NA),
      plot.margin = ggplot2::margin(18, 20, 14, 20)
    )
}

waste_legend_table <- function(plot, metric) {
  scale <- plot$scales$get_scales("fill")
  values <- scale$get_breaks()
  labels <- scale$get_labels(values)
  if (anyNA(plot$data$value)) {
    values <- c(values, NA_real_)
    labels <- c(labels, "No projection")
  }
  data.frame(metric = metric, value_percent = values, label = labels, hex_colour = scale$map(values))
}

plot_waste_by_state <- function(area = "NSW", output = NULL,
                               csv_path = file.path(waste_plot_dir, waste_csv),
                               shape_path = waste_boundaries, gccsa_path = waste_gccsa_boundaries,
                               metrics = waste_metric, legend_csv = NULL,
                               scale = c("national", "area")) {
  scale <- match.arg(scale)
  metrics <- match.arg(metrics, names(waste_metrics), several.ok = TRUE)
  format <- if (is.null(output)) "" else tolower(tools::file_ext(output))
  if (!is.null(output) && !format %in% c("png", "pdf")) stop("Use a .png or .pdf output path.")
  if (format == "png" && length(metrics) > 1L) stop("Choose one metric per PNG or use a PDF.")
  if (!is.null(legend_csv) && tolower(tools::file_ext(legend_csv)) != "csv") {
    stop("Use a .csv path for the legend table.")
  }
  data <- read_waste_projections(csv_path)
  gccsa <- read_gccsa(gccsa_path)
  target <- resolve_waste_area(area, gccsa)
  shapes <- sf::st_read(shape_path, quiet = TRUE)
  shapes <- shapes[shapes$STE_NAME26 == target$state & !sf::st_is_empty(shapes), ]
  if (target$type == "gccsa") {
    lookup <- lga_to_gccsa(shape_path, gccsa)
    shapes <- shapes[shapes$LGA_CODE26 %in% lookup$LGA_CODE26[lookup$GCC_CODE21 == target$code], ]
  }
  if (!nrow(shapes)) stop("No LGA boundaries found for ", target$label)
  councils <- data[data$code %in% shapes$LGA_CODE26, ]
  if (!nrow(councils)) stop("No council rows found for ", target$label)
  if (anyDuplicated(councils$code)) stop("Duplicate LGA codes in the waste data for ", target$label)
  if (any(!councils$code %in% shapes$LGA_CODE26)) {
    warning("Missing boundaries for: ", paste(councils$council[!councils$code %in% shapes$LGA_CODE26],
                                             collapse = ", "))
  }
  shapes <- sf::st_make_valid(sf::st_transform(shapes, 3577))
  shapes <- sf::st_simplify(shapes, preserveTopology = TRUE, dTolerance = 100)
  matched <- match(shapes$LGA_CODE26, councils$code)
  plots <- lapply(setNames(metrics, metrics), function(metric) {
    shapes[[metric]] <- councils[[metric]][matched]
    reference <- if (scale == "area") councils[[metric]] else data[[metric]]
    note <- if (scale == "area") paste("Colour scale is fitted to", target$label, "only.") else
      "Colour scale uses the same limits across Australia."
    draw_waste_map(shapes, reference, target$label, metric, note)
  })
  if (!is.null(output)) {
    map_only <- lapply(plots, function(plot) {
      plot + ggplot2::labs(title = NULL, subtitle = NULL, caption = NULL) +
        ggplot2::theme(legend.position = "none", plot.margin = ggplot2::margin(),
                      plot.background = ggplot2::element_blank(),
                      panel.background = ggplot2::element_blank())
    })
    dir.create(dirname(output), recursive = TRUE, showWarnings = FALSE)
    if (format == "pdf") {
      grDevices::pdf(output, width = 10, height = 8, bg = "transparent",
                     title = paste(target$label, "FY27-28 council waste"))
      on.exit(grDevices::dev.off(), add = TRUE)
      for (plot in map_only) print(plot)
    } else {
      ggplot2::ggsave(output, map_only[[1]], width = 10, height = 8, dpi = 300, bg = "transparent")
    }
  }
  if (!is.null(legend_csv)) {
    tables <- Map(waste_legend_table, plots, names(plots))
    dir.create(dirname(legend_csv), recursive = TRUE, showWarnings = FALSE)
    write.csv(do.call(rbind, tables), legend_csv, row.names = FALSE, na = "")
  }
  invisible(plots)
}

show_waste_by_state <- function(area = waste_state, metric = waste_metric, scale = "national") {
  metric <- match.arg(metric, names(waste_metrics))
  plots <- plot_waste_by_state(area, metrics = metric, scale = scale)
  print(plots[[metric]])
  invisible(plots)
}

if (interactive()) {
  show_waste_by_state()
} else if (sys.nframe() == 0L) {
  args <- commandArgs(trailingOnly = TRUE)
  if (length(args) > 3L) stop("Usage: Rscript plot_waste_by_state.R [STATE or GCCSA] [OUTPUT.png or .pdf] [LEGEND.csv]")
  area <- if (length(args)) args[1] else "NSW"
  output <- if (length(args) >= 2L) args[2] else
    file.path(waste_plot_dir, "output",
              paste0(gsub("[^A-Za-z0-9]+", "_", area), "_FY27-28_residual_change.png"))
  legend_csv <- if (length(args) == 3L) args[3] else NULL
  plot_waste_by_state(area, output, metrics = "change", legend_csv = legend_csv)
  message("Saved ", normalizePath(output))
  if (!is.null(legend_csv)) message("Saved ", normalizePath(legend_csv))
}

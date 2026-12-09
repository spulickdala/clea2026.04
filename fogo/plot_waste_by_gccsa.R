# FY27-28 council waste choropleths within one GCCSA (Greater Capital City Statistical Area),
# from the Waste decomposition v2 CSV. Councils are assigned to the GCCSA they overlap most.
# Colours: blues only, darker = bigger year-on-year fall in residual share. The colour scale is
# fitted to the councils in the chosen GCCSA only, so it is not comparable between maps.
#
# Terminal (from the repo root, or use the full path to this script):
#   Rscript fogo/plot_waste_by_gccsa.R "Greater Sydney"
#   Rscript fogo/plot_waste_by_gccsa.R "Rest of Vic." out.png legend.csv  # legend CSV defaults to out_legend.csv
#   GCCSA can be a name or a code, e.g. 1GSYD, 2GMEL, 2RVIC.
#
# RStudio / R console:
#   Open this file and click Source, or run source("fogo/plot_waste_by_gccsa.R").
#   The map for waste_gccsa and waste_metric opens in the Plots pane.
#   show_waste_by_gccsa("Greater Melbourne")
#   plot_waste_by_gccsa("Greater Sydney", output = "sydney.png", legend_csv = "sydney_legend.csv")
#
# Requires ggplot2, sf and scales, plus the LGA and GCCSA shapefiles in
# municipal-growth/data/shapefiles. Terminal runs save a transparent PNG (map only: no title,
# legend or labels) and a legend table CSV in fogo/output/.

waste_gccsa <- "Greater Sydney"
waste_metric <- "change"  # Relative fall in residual share from FY26-27 to FY27-28.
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

waste_metrics <- c(
  recycling = "Dry recycling share",
  residual = "Residual waste share",
  organics = "Organics share",
  change = "Relative fall in residual share vs FY26-27 (darker = bigger change)"
)

waste_shapefile_dir <- file.path(waste_plot_dir, "..", "municipal-growth", "data", "shapefiles")
waste_lga_boundaries <- file.path(waste_shapefile_dir, "LGA_2026_AUST_SHP_GDA2020", "LGA_2026_AUST_GDA2020.shp")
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

  year_column <- function(section) {
    col <- which(section_at_column == section & labels == "2027-28")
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

# Resolve "Greater Sydney", "Rest of Vic." or "1GSYD" to one GCCSA row.
resolve_gccsa <- function(area, gccsa) {
  key <- trimws(toupper(area))
  hit <- which(key == toupper(gccsa$GCC_NAME21) | key == toupper(gccsa$GCC_CODE21))
  if (length(hit) != 1L) {
    stop("Choose a GCCSA: ", paste0(gccsa$GCC_NAME21, " (", gccsa$GCC_CODE21, ")", collapse = ", "))
  }
  gccsa[hit, ]
}

# Assign each LGA to the GCCSA it overlaps most (a few LGAs straddle a boundary).
lga_to_gccsa <- function(lga, gccsa) {
  simplify <- function(x) sf::st_make_valid(sf::st_simplify(x, preserveTopology = TRUE, dTolerance = 500))
  pieces <- suppressWarnings(sf::st_intersection(simplify(lga)["LGA_CODE26"], simplify(gccsa)["GCC_CODE21"]))
  pieces$overlap <- as.numeric(sf::st_area(pieces))
  pieces <- sf::st_drop_geometry(pieces)
  pieces <- pieces[order(-pieces$overlap), ]
  pieces[!duplicated(pieces$LGA_CODE26), c("LGA_CODE26", "GCC_CODE21")]
}

draw_waste_map <- function(boundaries, reference, title, metric, scale_note) {
  # Blues only: one sequential ramp, light = small value, dark = large value.
  blues <- c("#EAF1FA", "#C6DBEF", "#9ECAE1", "#6BAED6", "#3182BD", "#08519C", "#08306B")
  # Limits come from the councils in this GCCSA only, so nothing is clipped.
  if (metric == "change") {
    # Signed change: residual share falls, so values are 0 or negative. 0% is palest, the biggest fall darkest.
    boundaries$value <- boundaries[[metric]]
    limits <- c(-max(1, ceiling(max(abs(reference), na.rm = TRUE))), 0)
    blues <- rev(blues)
    legend_labels <- scales::label_percent(scale = 1)
  } else {
    boundaries$value <- boundaries[[metric]]
    limits <- c(floor(min(reference, na.rm = TRUE)), ceiling(max(reference, na.rm = TRUE)))
    if (limits[1] == limits[2]) limits <- limits + c(-1, 1)
    legend_labels <- scales::label_percent(scale = 1)
  }
  is_zero <- function(value) metric == "change" & !is.na(value) & value == 0
  missing_note <- if (anyNA(boundaries$value)) " Grey indicates no projection." else ""
  ggplot2::ggplot(boundaries) +
    # On the change map, councils with 0% change are left unfilled (transparent) with just their border.
    ggplot2::geom_sf(data = function(d) d[is_zero(d$value), ], fill = NA,
                     colour = "#4D5B6C", linewidth = 0.2) +
    ggplot2::geom_sf(data = function(d) d[!is_zero(d$value), ], ggplot2::aes(fill = value),
                     colour = "#4D5B6C", linewidth = 0.2) +
    ggplot2::scale_fill_gradientn(colours = blues, limits = limits, oob = scales::squish,
                                  labels = legend_labels, na.value = "#BDBDBD", name = NULL) +
    ggplot2::coord_sf(datum = NA) +
    ggplot2::labs(title = paste(title, "| FY27-28"),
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

# One row per colour stop of the ramp (low to high), plus a row for councils with no projection.
waste_legend_table <- function(plot, metric) {
  scale <- plot$scales$get_scales("fill")
  limits <- scale$get_limits()
  values <- seq(limits[1], limits[2], length.out = 7L)
  table <- data.frame(metric = metric, value_percent = round(values, 1),
                      label = scale$get_labels(values), hex_colour = scale$map(values))
  if (metric == "change") table$hex_colour[values == 0] <- "transparent"  # 0% councils are unfilled
  if (anyNA(plot$data$value)) {
    table <- rbind(table, data.frame(metric = metric, value_percent = NA_real_,
                                     label = "No projection", hex_colour = "#BDBDBD"))
  }
  table
}

plot_waste_by_gccsa <- function(area = waste_gccsa, output = NULL,
                                csv_path = file.path(waste_plot_dir, waste_csv),
                                lga_path = waste_lga_boundaries, gccsa_path = waste_gccsa_boundaries,
                                metrics = waste_metric, legend_csv = NULL) {
  metrics <- match.arg(metrics, names(waste_metrics), several.ok = TRUE)
  format <- if (is.null(output)) "" else tolower(tools::file_ext(output))
  if (!is.null(output) && !format %in% c("png", "pdf")) stop("Use a .png or .pdf output path.")
  if (format == "png" && length(metrics) > 1L) stop("Choose one metric per PNG or use a PDF.")
  if (!is.null(legend_csv) && tolower(tools::file_ext(legend_csv)) != "csv") {
    stop("Use a .csv path for the legend table.")
  }
  data <- read_waste_projections(csv_path)
  gccsa <- read_gccsa(gccsa_path)
  target <- resolve_gccsa(area, gccsa)
  label <- target$GCC_NAME21

  lga <- sf::st_read(lga_path, quiet = TRUE)
  lga <- sf::st_make_valid(sf::st_transform(lga[!sf::st_is_empty(lga), ], 3577))
  lookup <- lga_to_gccsa(lga, gccsa)
  shapes <- lga[lga$LGA_CODE26 %in% lookup$LGA_CODE26[lookup$GCC_CODE21 == target$GCC_CODE21], ]
  if (!nrow(shapes)) stop("No LGA boundaries found for ", label)
  councils <- data[data$code %in% shapes$LGA_CODE26, ]
  if (!nrow(councils)) stop("No council rows found for ", label)
  if (anyDuplicated(councils$code)) stop("Duplicate LGA codes in the waste data for ", label)
  if (any(!councils$code %in% shapes$LGA_CODE26)) {
    warning("Missing boundaries for: ", paste(councils$council[!councils$code %in% shapes$LGA_CODE26],
                                             collapse = ", "))
  }
  shapes <- sf::st_simplify(shapes, preserveTopology = TRUE, dTolerance = 100)
  matched <- match(shapes$LGA_CODE26, councils$code)
  scale_note <- paste("Colour scale is fitted to councils in", label, "only.")
  plots <- lapply(setNames(metrics, metrics), function(metric) {
    shapes[[metric]] <- councils[[metric]][matched]
    draw_waste_map(shapes, councils[[metric]], label, metric, scale_note)
  })
  if (!is.null(output)) {
    map_only <- lapply(plots, function(plot) {
      plot + ggplot2::labs(title = NULL, subtitle = NULL, caption = NULL) +
        ggplot2::theme(legend.position = "none", plot.margin = ggplot2::margin(),
                      plot.background = ggplot2::element_blank(),
                      panel.background = ggplot2::element_blank())
    })
    dir.create(dirname(output), recursive = TRUE, showWarnings = FALSE)
    if (format == "pdf") 
      grDevices::pdf(output, width = 10, height = 8, bg = "transparent",
                     title = paste(label, "FY27-28 council waste"))
      on.exit(grDevices::dev.off(), add = TRUE)
      for (plot in map_only) print(plot)
    } else {
      ggplot2::ggsave(output, map_only[[1]], width = 10, height = 8, dpi = 600, bg = "transparent")
    }
  }
  if (!is.null(legend_csv)) {
    tables <- Map(waste_legend_table, plots, names(plots))
    dir.create(dirname(legend_csv), recursive = TRUE, showWarnings = FALSE)
    write.csv(do.call(rbind, tables), legend_csv, row.names = FALSE, na = "")
  }
  invisible(plots)
}

show_waste_by_gccsa <- function(area = waste_gccsa, metric = waste_metric) {
  metric <- match.arg(metric, names(waste_metrics))
  plots <- plot_waste_by_gccsa(area, metrics = metric)
  print(plots[[metric]])
  invisible(plots)
}

if (interactive()) {
  show_waste_by_gccsa()
} else if (sys.nframe() == 0L) {
  args <- commandArgs(trailingOnly = TRUE)
  if (length(args) > 3L) stop("Usage: Rscript plot_waste_by_gccsa.R [GCCSA] [OUTPUT.png or .pdf] [LEGEND.csv]")
  area <- if (length(args)) args[1] else waste_gccsa
  output <- if (length(args) >= 2L) args[2] else
    file.path(waste_plot_dir, "output",
              paste0(gsub("[^A-Za-z0-9]+", "_", area), "_FY27-28_residual_change.png"))
  legend_csv <- if (length(args) == 3L) args[3] else sub("\\.(png|pdf)$", "_legend.csv", output)
  plot_waste_by_gccsa(area, output, metrics = "change", legend_csv = legend_csv)
  message("Saved ", normalizePath(output))
  message("Saved ", normalizePath(legend_csv))
}

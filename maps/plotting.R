# =============================================================================
# Static growth map with your own colour theme: edit the settings, then run
# =============================================================================
#
# For use in the R console / RStudio. Set the working directory to the project folder, edit
# the SETTINGS below, then run the whole script. The map is stored in `p` and drawn in
# the plot pane. Change a setting and run again: the data is loaded only the first time,
# so reruns are fast.
#
# Layout of this file:
#   1. SETTINGS        the only part you normally edit
#   2. Data            loads the dashboard's data (first run only)
#   3. Functions       geometry, colour scale, checks, drawing (no need to edit)
#   4. Run             builds the map, saves the legend/map, draws it
#
# To see the valid area names for `within`, run e.g.   list_areas("GCCSA")


# =============================================================================
# 1. SETTINGS
# =============================================================================

# ---- What to map ----
# Resolution: "State", "GCCSA", "Cleanaway solids region",
#             "Cleanaway solids region (Metro merged)" (QLD and VIC Metro as one area each),
#             "Cleanaway technical services region", "SA4" or "LGA"
level <- "Cleanaway solids region"

# "year"    = growth in one year (set `year`)
# "overall" = growth from the base year (2024-25) to the last year (2029-30)
measure <- "overall"
year <- "2027-28"                 # used when measure = "year"

# "1. Linear growth" or "3. Hybrid"
method <- "3. Hybrid"

# Restrict to areas inside a higher-level area (and zoom to them), or NULL for all of
# Australia. Names: State, GCCSA, SA4, "Cleanaway solids region",
# "Cleanaway solids region (Metro merged)", "Cleanaway technical services region". Several entries combine with AND. Examples:
#   within <- list(GCCSA = "Greater Melbourne")
#   within <- list(State = c("Queensland", "New South Wales"))
#   within <- list(GCCSA = "Greater Melbourne", SA4 = "Melbourne - West")
#   within <- list("Cleanaway solids region (Metro merged)" = "QLD Metro")   # all of QLD Metro
within <- NULL#list("Cleanaway solids region" = c("QLD Metro Remaining", "QLD Metro South East"))

# ---- Output ----
font <- "Public Sans"             # must be installed on your computer
file <- NULL#"QLD_LGA_FY27.png"                      # save the map to this file in maps/output/ (.png or .pdf), or NULL to just draw it
# (the background is always transparent in saved files; the RStudio plot pane shows white)

# ---- Colours ----
# Your colours, low growth to high growth (two or more hex codes).
# Odd number: diverging, middle colour = zero growth. Even number: sequential.
colours <- c("#A4A4A4", "#B9B9B9", "#CFCFCF", "#E5E5E5",
             "#FCFCFC",
             "#C6D0DC", "#90A6BD", "#505C88", "#001C55")

# The colour scale is always set from ALL of Australia, never from the zoomed selection, so
# a colour means the same growth on the national map and on every zoom-in.
# `scale_level` is the level whose Australia-wide values set it: NULL = same as `level`.
# To share one scale across maps at different levels (e.g. a Cleanaway-region national map
# plus LGA zoom-ins) use the same value in every run, e.g. scale_level <- "LGA".
# Areas beyond the scale get the end colour.
scale_level <- "LGA"

# ---- Zooming in (only applies when `within` is set) ----
#   detail          boundary smoothness in metres: smaller = smoother but slower. 50 is smooth
#                   at city scale; use 0 for the full-resolution boundaries.
#   show_context    also draw the neighbouring areas (same level) around the zoomed area,
#                   in `context_colour`, with no value or label. They sit outside the
#                   colour scale and legend.
#   zoom_pad        space around the selected areas, as a fraction of their size
#                   (more padding = more neighbours shown)
detail <- 20
show_context <- TRUE
context_colour <- "#f2f2f2"
zoom_pad <- 0.1

# ---- Boundary ----
# Draw an outline around the outer edge of the mapped areas (e.g. a merged region), in
# `boundary_colour`. Lines between the areas inside it are not drawn.
show_boundary <- FALSE
boundary_colour <- "#001C55"
boundary_width <- 0.4

# ---- Labels ----
# Label each area with its growth rate (TRUE/FALSE), and how it looks. Labels sit inside
# each area; where they would overlap some are skipped, so for crowded maps (e.g. all
# LGAs) use `within` to zoom in or make `label_size` smaller.
show_labels <- FALSE
label_digits <- 1                 # decimal places in the percentage
label_size <- 3                   # text size

# ---- Legend ----
# Show it on the map (TRUE/FALSE), and/or save it as its own file (.png, .pdf or .svg;
# NULL = don't). It matches the map's colours exactly.
show_legend <- FALSE
legend_file <- "legend_annual.png"

# =============================================================================
# 2. Data (first run only)
# =============================================================================

# results_app.R only defines the data, helpers and the Shiny app object; sourcing it does
# not launch the app. The first run takes a few seconds, and the first zoomed map about 20
# seconds while full-resolution boundaries are read.
# The project folder is the one containing model/, wherever R was started from.
project_root <- local({
  d <- normalizePath(getwd())
  while (!dir.exists(file.path(d, "model")) && dirname(d) != d) d <- dirname(d)
  d
})
if (!exists(".env", inherits = FALSE)) {
  .env <- new.env()
  suppressMessages(source(file.path(project_root, "dashboards", "results_app.R"), local = .env))
}


# =============================================================================
# 3. Functions
# =============================================================================

# ---- Areas and checks ----

# The five levels that can be used for `within` (LGA is only a map level)
.area_levels <- function() setdiff(names(.env$LEVELS), "LGA")

# Area names available for a level, e.g. list_areas("GCCSA")
list_areas <- function(level) {
  if (!level %in% .area_levels()) stop("`level` must be one of: ", paste(.area_levels(), collapse = ", "))
  sort(unique(.env$lgas[[.env$LEVELS[[level]]]]))
}

# Stop with a clear message if a setting is invalid
check_settings <- function() {
  e <- .env
  if (!level %in% names(e$LEVELS)) stop("`level` must be one of: ", paste(names(e$LEVELS), collapse = ", "))
  if (!is.null(scale_level) && !scale_level %in% names(e$LEVELS))
    stop("`scale_level` must be NULL or one of: ", paste(names(e$LEVELS), collapse = ", "))
  if (!method %in% e$METHODS) stop("`method` must be one of: ", paste(e$METHODS, collapse = ", "))
  if (!measure %in% c("year", "overall")) stop("`measure` must be \"year\" or \"overall\"")
  if (measure == "year" && !year %in% e$shown_years) stop("`year` must be one of: ", paste(e$shown_years, collapse = ", "))
  for (f in names(within)) {
    if (!f %in% .area_levels()) stop("`within` names must be one of: ", paste(.area_levels(), collapse = ", "))
    bad <- setdiff(within[[f]], e$lgas[[e$LEVELS[[f]]]])
    if (length(bad)) stop("Unknown ", f, ": ", paste(bad, collapse = ", "), ". See list_areas(\"", f, "\")")
  }
}

# Areas at `level` that have any LGA inside every `within` filter
areas_within <- function(level, within) {
  e <- .env
  keep <- rep(TRUE, nrow(e$lgas))
  for (f in names(within)) keep <- keep & e$lgas[[e$LEVELS[[f]]]] %in% within[[f]]
  unique(e$lgas[[e$LEVELS[[level]]]][keep])
}

# ---- Geometry ----

# The dashboard's boundaries are simplified to ~500 m, which looks blocky when zoomed in.
# For zoomed maps the LGA boundaries are read at full resolution (once per session), merged
# to `level`, and simplified only lightly (`detail`). Results are cached in `.fine`.
.fine <- new.env()
fine_geometry <- function(level, areas, detail) {
  e <- .env
  if (is.null(.fine$lga)) {
    message("Reading full-resolution LGA boundaries (first zoomed map only)...")
    lg <- sf::st_read(e$lga_shp, quiet = TRUE)
    lg <- lg[!sf::st_is_empty(lg), c("LGA_CODE26", "geometry")]
    .fine$lga <- sf::st_make_valid(sf::st_transform(lg, 3577))
    .fine$cache <- list()
  }
  key <- paste(level, detail, areas)
  todo <- areas[!key %in% names(.fine$cache)]
  if (length(todo)) {
    lg <- .fine$lga
    lg$area <- e$lgas[[e$LEVELS[[level]]]][match(lg$LGA_CODE26, e$lgas[["LGA code (2025)"]])]
    lg <- lg[lg$area %in% todo, ]
    geom <- sf::st_geometry(lg)
    parts <- split(seq_along(geom), lg$area)
    out <- lapply(parts, function(i) {
      u <- if (level == "LGA") geom[i] else sf::st_union(geom[i])
      if (detail > 0) u <- sf::st_simplify(u, preserveTopology = TRUE, dTolerance = detail)
      u
    })
    for (a in names(out)) .fine$cache[[paste(level, detail, a)]] <- out[[a]]
  }
  have <- areas[key %in% names(.fine$cache)]
  sf::st_sf(area = have, crs = 3577,
            geometry = do.call(c, lapply(paste(level, detail, have), function(k) sf::st_geometry(.fine$cache[[k]]))))
}

# Mainland + Tasmania, leaving the remote islands out of view
australia_bbox <- function() {
  sf::st_transform(sf::st_as_sfc(sf::st_bbox(
    c(xmin = 112, xmax = 154.5, ymin = -44, ymax = -9.5), crs = 4326)), 3577) |> sf::st_bbox()
}

# Growth values (area, name, value) for a level, for the chosen method and measure,
# covering all of Australia. "overall" is population(last year) / population(base year) - 1.
growth_table <- function(level) {
  e <- .env
  g <- e$growth[e$growth$level == level & e$growth$method == method, ]
  if (measure == "year") {
    d <- g[g$year == year, ]
    return(data.frame(area = d$area, name = d$name, value = d$growth_annual))
  }
  a <- g[g$year == e$years[1], ]
  b <- g[g$year == tail(e$years, 1), ]
  data.frame(area = b$area, name = b$name, value = b$population / a$population[match(b$area, a$area)] - 1)
}

# What to draw: the areas (`g`, with a `value` column), the view (`bbox`) and, when
# zooming, the grey neighbours (`context`)
map_data <- function(d) {
  e <- .env
  if (!length(within)) {
    g <- merge(e$area_geometry(level), d[c("area", "name", "value")], by = "area")
    return(list(g = g, bbox = australia_bbox(), context = NULL))
  }

  sel <- intersect(areas_within(level, within), d$area)
  if (!length(sel)) stop("No areas match the `within` filters at level ", level)
  g <- merge(fine_geometry(level, sel, detail), d[c("area", "name", "value")], by = "area")

  bb <- sf::st_bbox(g)
  pad <- zoom_pad * max(bb[["xmax"]] - bb[["xmin"]], bb[["ymax"]] - bb[["ymin"]])
  bbox <- sf::st_bbox(c(xmin = bb[["xmin"]] - pad, xmax = bb[["xmax"]] + pad,
                        ymin = bb[["ymin"]] - pad, ymax = bb[["ymax"]] + pad), crs = sf::st_crs(3577))

  context <- NULL
  if (show_context) {
    # Neighbours: areas that touch the view, found on the light boundaries first so only
    # those few are rebuilt at full detail
    coarse <- e$area_geometry(level)
    near <- coarse$area[lengths(sf::st_intersects(coarse, sf::st_as_sfc(bbox))) > 0]
    near <- setdiff(near, sel)
    if (length(near)) context <- fine_geometry(level, near, detail)
  }
  list(g = g, bbox = bbox, context = context)
}

# ---- Colour scale ----

# The palette is spread evenly over a range centred on zero (odd number of colours,
# "diverging") or over the data's range (even number, "sequential"), with the ends trimmed
# at the 98th (or 2nd/98th) percentile so a few extreme small areas don't wash out the
# rest. The legend covers only the range actually present, so every colour in it appears
# on the map. `values` are Australia-wide (see `scale_level`), not just the selection.
colour_scale <- function(values) {
  pal <- scales::gradient_n_pal(colours)
  if (length(colours) %% 2 == 1) {
    cap <- quantile(abs(values), 0.98, na.rm = TRUE, names = FALSE)
    full <- c(-cap, cap)                                  # range the whole palette spans
    lim <- range(scales::squish(values, full), na.rm = TRUE)
  } else {
    full <- quantile(values, c(0.02, 0.98), na.rm = TRUE, names = FALSE)
    lim <- full
  }
  # Palette colours at the ends of `lim`, plus the palette's own stops that fall between
  pos <- seq(full[1], full[2], length.out = length(colours))
  stops <- c(lim[1], pos[pos > lim[1] & pos < lim[2]], lim[2])
  list(pal = pal, full = full, lim = lim,
       stop_cols = pal(scales::rescale(stops, from = full)),
       stop_values = scales::rescale(stops, from = lim))
}

# ---- Drawing ----

transparent <- function() ggplot2::element_rect(fill = "transparent", colour = NA)

draw_map <- function(md, sc) {
  e <- .env
  g <- md$g
  bbox <- md$bbox

  p <- ggplot2::ggplot() +
    (if (!is.null(md$context))
      ggplot2::geom_sf(data = md$context, fill = context_colour, colour = "#fcfcfb", linewidth = 0.1)) +
    ggplot2::geom_sf(data = g, ggplot2::aes(fill = value), colour = "#fcfcfb", linewidth = 0.1) +
    ggplot2::scale_fill_gradientn(colours = sc$stop_cols, values = sc$stop_values, limits = sc$lim,
                                  oob = scales::squish, labels = function(x) e$pct(x), name = NULL) +
    ggplot2::coord_sf(xlim = as.numeric(bbox[c("xmin", "xmax")]), ylim = as.numeric(bbox[c("ymin", "ymax")]),
                      datum = NA) +
    ggplot2::theme_void(base_size = 13, base_family = font) +
    ggplot2::theme(legend.position = "bottom", legend.direction = "horizontal",
                   legend.key.width = ggplot2::unit(1.2, "cm"), legend.key.height = ggplot2::unit(0.4, "cm"),
                   plot.margin = ggplot2::margin(8, 8, 8, 8),
                   plot.background = transparent(), panel.background = transparent(),
                   legend.background = transparent())

  if (show_boundary) {
    outline <- sf::st_boundary(sf::st_union(sf::st_geometry(g)))
    p <- p + ggplot2::geom_sf(data = outline, colour = boundary_colour, linewidth = boundary_width, fill = NA)
  }
  if (show_labels) p <- add_labels(p, g, bbox, sc)
  p
}

# Growth-rate text in each area, black or white for contrast with the fill
add_labels <- function(p, g, bbox, sc) {
  fill_hex <- sc$pal(scales::rescale(scales::squish(g$value, sc$full), from = sc$full))
  g$label <- .env$pct(g$value, label_digits)
  g$label_colour <- ifelse(colSums(grDevices::col2rgb(fill_hex) * c(0.299, 0.587, 0.114)) < 140, "#ffffff", "#2b2b29")

  pts <- suppressWarnings(sf::st_point_on_surface(g))  # a point guaranteed to be inside each area
  xy <- sf::st_coordinates(pts)
  pts <- pts[xy[, 1] >= bbox[["xmin"]] & xy[, 1] <= bbox[["xmax"]] &
               xy[, 2] >= bbox[["ymin"]] & xy[, 2] <= bbox[["ymax"]], ]
  pts <- pts[order(-as.numeric(sf::st_area(g[match(pts$area, g$area), ]))), ]  # big areas win overlaps
  p + ggplot2::geom_sf_text(data = pts, ggplot2::aes(label = label, colour = label_colour),
                            size = label_size, family = font, check_overlap = TRUE) +
    ggplot2::scale_colour_identity()
}

# Save just the legend: pull it out of the plot as its own file
save_legend <- function(p, path) {
  grobs <- ggplot2::ggplotGrob(p)$grobs
  legend <- grobs[[which(vapply(grobs, function(x) grepl("guide-box", x$name), logical(1)))[1]]]
  ggplot2::ggsave(path, legend, width = 4, height = 0.9, bg = "transparent")
}


# =============================================================================
# 4. Run
# =============================================================================

check_settings()

# Mapped values, and the Australia-wide values that set the colour scale
d <- growth_table(level)
if (is.null(scale_level)) scale_level <- level
scale_values <- growth_table(scale_level)$value

md <- map_data(d)
sc <- colour_scale(scale_values)
p  <- draw_map(md, sc)

# Saved files go to maps/output/ (a full path elsewhere is used as it is)
out_path <- function(f) {
  if (grepl("^(/|~|[A-Za-z]:)", f)) return(f)
  dir.create(file.path(project_root, "maps", "output"), showWarnings = FALSE)
  file.path(project_root, "maps", "output", f)
}
if (!is.null(legend_file)) save_legend(p, out_path(legend_file))
if (!show_legend) p <- p + ggplot2::theme(legend.position = "none")
if (!is.null(file)) ggplot2::ggsave(out_path(file), p, width = 9, height = 7, dpi = 200, bg = "transparent")
print(p)


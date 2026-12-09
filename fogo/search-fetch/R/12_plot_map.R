# 12_plot_map.R
# Map of FOGO status by LGA.
#   dark green      = Rolled out
#   lighter green   = Announced / Trial, lighter the further into the future (by planned FY)
#   gray            = no FOGO info (None found, GO only)
#   very pale gray  = N/A - no council (unincorporated)
#
# RUN IT IN RSTUDIO / THE R CONSOLE:
#   1. setwd() to the project folder (the one containing R/, output/ and shapefiles/)
#   2. source("R/12_plot_map.R")                      # draws everything with the settings below
#      or, for one-offs:
#      p <- fogo_map(background = FALSE)               # returns a ggplot you can print / tweak
#      save_fogo_maps(background = FALSE)              # writes the map-only files
# From a terminal it also works:  Rscript R/12_plot_map.R
#
# background = TRUE   title, legend and white page background
# background = FALSE  just the map: no title, legend or page background, transparent PNG
#                     (drop it straight into slides; the colours are in the legend of the TRUE version)
#
# Needs: sf, ggplot2, openxlsx, dplyr, stringr

# ---- settings (edit these) ----------------------------------------------------------------------
xlsx_path   <- "output/fogo_clean.xlsx"
shp_path    <- "shapefiles/LGA_2026_AUST_SHP_GDA2020/LGA_2026_AUST_GDA2020.shp"
out_dir     <- "output/maps"
background  <- TRUE        # FALSE = map only, transparent, no text
make_zooms  <- TRUE        # also write Sydney / Melbourne / SEQ / Adelaide / Perth / Hobart close-ups
dpi         <- 200
# colours
col_rolled  <- "#00441B"
col_plan    <- c("#4CAF50", "#D4EDC9")     # soonest planned FY -> latest planned FY
col_plan_nodate <- "#8FCB8A"
col_noinfo  <- "#BDBDBD"
col_nocouncil <- "#F2F2F2"
col_lga_line <- "white"
col_state_line <- "#4A4A4A"
# -------------------------------------------------------------------------------------------------

suppressPackageStartupMessages({ library(sf); library(ggplot2); library(openxlsx); library(dplyr); library(stringr) })
sf_use_s2(FALSE)

# in a terminal you can still override the workbook path: Rscript R/12_plot_map.R other.xlsx
if (!interactive()) { a <- commandArgs(trailingOnly = TRUE); if (length(a) >= 1) xlsx_path <- a[1] }

fy_label <- function(y) sprintf("FY%02d-%02d", y %% 100, (y + 1) %% 100)

# ---- data ----------------------------------------------------------------------------------------
load_fogo_map_data <- function() {
  if (!file.exists(shp_path)) stop("Can't find ", shp_path, ". setwd() to the project folder first (getwd() is ", getwd(), ").")
  if (!file.exists(xlsx_path)) stop("Can't find ", xlsx_path, ".")
  d <- read.xlsx(xlsx_path, sheet = "Councils", check.names = FALSE)[, c("lga", "state", "status", "year_started", "planned_start")]
  d$plan_fy <- suppressWarnings(2000L + as.integer(str_match(d$planned_start, "FY(\\d{2})-\\d{2}")[, 2]))
  d$cat <- case_when(
    d$status == "Rolled out" ~ "Rolled out",
    d$status %in% c("Announced", "Trial") & !is.na(d$plan_fy) ~ paste("Planned", fy_label(d$plan_fy)),
    d$status %in% c("Announced", "Trial") ~ "Planned (no date)",
    d$status == "N/A - no council" ~ "No council",
    TRUE ~ "No info")

  plan_levels <- sort(unique(d$cat[str_starts(d$cat, "Planned FY")]))
  plan_cols <- if (length(plan_levels)) setNames(colorRampPalette(col_plan)(length(plan_levels)), plan_levels) else c()
  pal <- c("Rolled out" = col_rolled, plan_cols, "Planned (no date)" = col_plan_nodate,
           "No info" = col_noinfo, "No council" = col_nocouncil)
  d$cat <- factor(d$cat, levels = names(pal))

  g <- st_read(shp_path, quiet = TRUE) |> st_make_valid()
  g <- g[!is.na(g$LGA_NAME26) & !str_detect(g$LGA_NAME26, "(?i)no usual address|migratory|outside"), ]
  g <- st_transform(g, 3577)                                        # GDA94 / Australian Albers
  g$lga <- g$LGA_NAME26
  m <- left_join(g, d, by = "lga")
  if (any(is.na(m$status))) message("Shapes without data (drawn as 'No info'): ", paste(m$lga[is.na(m$status)], collapse = "; "))
  if (length(setdiff(d$lga, g$lga))) message("Data rows without a shape: ", paste(setdiff(d$lga, g$lga), collapse = "; "))
  m$cat[is.na(m$cat)] <- "No info"

  # simplified copy for the national view, and state outlines
  m_nat <- st_simplify(m, dTolerance = 700, preserveTopology = TRUE)
  states <- m_nat |> st_buffer(1500) |> group_by(STE_NAME26) |> summarise(.groups = "drop") |> st_buffer(-1500)   # buffer in/out closes slivers so no stray lines
  list(m = m, m_nat = m_nat, states = states, pal = pal)
}

# ---- plotting ------------------------------------------------------------------------------------
national_view <- list(lon = c(112.8, 154), lat = c(-44.8, -10.4))
# view = NULL (whole country) or list(lon = c(min, max), lat = c(min, max))
fogo_map <- function(data = NULL, view = NULL, background = get("background", envir = globalenv()), title = "FOGO rollout by council") {
  if (is.null(data)) data <- load_fogo_map_data()
  if (is.null(view)) view <- national_view
  detail <- !is.null(attr(view, "zoom"))
  m <- if (detail) data$m else data$m_nat
  p <- ggplot() +
    geom_sf(data = m, aes(fill = cat), colour = col_lga_line, linewidth = if (detail) 0.2 else 0.06) +
    geom_sf(data = data$states, fill = NA, colour = col_state_line, linewidth = if (detail) 0.5 else 0.25) +
    scale_fill_manual(values = data$pal, drop = TRUE, name = NULL) +
    coord_sf(xlim = view$lon, ylim = view$lat, crs = 3577, default_crs = 4326, expand = FALSE) +
    theme_void(base_size = 12)
  if (background) {
    p <- p + labs(title = title, subtitle = "Planned years are financial years") +
      guides(fill = guide_legend(nrow = 2, byrow = TRUE)) +
      theme(legend.position = "bottom", legend.key.size = unit(0.45, "cm"),
            plot.title = element_text(face = "bold", size = 16, margin = margin(b = 2)),
            plot.subtitle = element_text(colour = "grey35", margin = margin(b = 6)),
            plot.background = element_rect(fill = "white", colour = NA),
            plot.margin = margin(10, 10, 10, 10))
  } else {
    p <- p + theme(legend.position = "none", plot.background = element_blank(), panel.background = element_blank(),
                   plot.margin = margin(0, 0, 0, 0))
  }
  p
}

# width / height (inches) that fit the view without empty margins
view_size <- function(view, width = 10, extra_h = 0) {
  box <- st_as_sfc(st_bbox(c(xmin = view$lon[1], xmax = view$lon[2], ymin = view$lat[1], ymax = view$lat[2]), crs = 4326)) |>
    st_segmentize(units::set_units(10, "km")) |> st_transform(3577)
  bb <- st_bbox(box)
  c(w = width, h = width * unname((bb["ymax"] - bb["ymin"]) / (bb["xmax"] - bb["xmin"])) + extra_h)
}

zoom_views <- list(
  sydney    = list(name = "Greater Sydney",        lon = c(150.4, 151.5), lat = c(-34.2, -33.5)),
  melbourne = list(name = "Greater Melbourne",     lon = c(144.3, 145.7), lat = c(-38.5, -37.4)),
  seq       = list(name = "South East Queensland", lon = c(152.3, 153.7), lat = c(-28.5, -26.8)),
  adelaide  = list(name = "Greater Adelaide",      lon = c(138.3, 139.1), lat = c(-35.4, -34.6)),
  perth     = list(name = "Greater Perth",         lon = c(115.5, 116.3), lat = c(-32.7, -31.4)),
  hobart    = list(name = "Hobart region",         lon = c(146.8, 147.9), lat = c(-43.2, -42.5)))


# ---- legend as its own image + csv ---------------------------------------------------------------------
meaning <- function(cat) dplyr::case_when(
  cat == "Rolled out" ~ "FOGO service running",
  str_starts(cat, "Planned FY") ~ paste0("Announced or trial; planned start in ", str_remove(cat, "Planned ")),
  cat == "Planned (no date)" ~ "Announced or trial; no planned date",
  cat == "No info" ~ "No FOGO found (None found or GO only)",
  cat == "No council" ~ "Unincorporated area, no council",
  TRUE ~ cat)

save_fogo_legend <- function(data, background = get("background", envir = globalenv())) {
  counts <- table(data$m$cat)
  leg <- data.frame(category = names(data$pal), colour = unname(data$pal), stringsAsFactors = FALSE)
  leg$councils <- as.integer(counts[leg$category]); leg$councils[is.na(leg$councils)] <- 0L
  leg$meaning <- meaning(leg$category)
  leg <- leg[leg$councils > 0, ]
  write.csv(leg, file.path(out_dir, "fogo_legend.csv"), row.names = FALSE)

  leg$y <- rev(seq_len(nrow(leg)))
  p <- ggplot(leg) +
    geom_tile(aes(x = 0, y = y, fill = category), width = 0.8, height = 0.8, colour = "grey60", linewidth = 0.2) +
    geom_text(aes(x = 0.6, y = y, label = category), hjust = 0, size = 4.2) +
    scale_fill_manual(values = setNames(leg$colour, leg$category), guide = "none") +
    scale_x_continuous(limits = c(-0.5, 4)) +
    theme_void(base_size = 12)
  p <- p + if (background) theme(plot.background = element_rect(fill = "white", colour = NA), plot.margin = margin(8, 8, 8, 8))
           else theme(plot.background = element_blank(), plot.margin = margin(0, 0, 0, 0))
  ggsave(file.path(out_dir, paste0("fogo_legend", if (background) "" else "_maponly", ".png")), p,
         width = 3.4, height = 0.38 * nrow(leg) + 0.2, dpi = dpi, bg = if (background) "white" else "transparent")
  invisible(leg)
}

save_fogo_maps <- function(background = get("background", envir = globalenv()), zooms = make_zooms) {
  dir.create(out_dir, recursive = TRUE, showWarnings = FALSE)
  data <- load_fogo_map_data()
  suffix <- if (background) "" else "_maponly"
  bgcol <- if (background) "white" else "transparent"
  save1 <- function(name, view, title, zoom = FALSE) {
    if (zoom) attr(view, "zoom") <- TRUE
    sz <- view_size(view, width = if (zoom) 8 else 10, extra_h = if (background) 1.4 else 0)
    ggsave(file.path(out_dir, paste0("fogo_", name, suffix, ".png")), fogo_map(data, view, background, title),
           width = sz[["w"]], height = sz[["h"]], dpi = dpi, bg = bgcol)
  }
  save1("australia", national_view, "FOGO rollout by council: Australia")
  if (zooms) for (nm in names(zoom_views)) { z <- zoom_views[[nm]]; save1(nm, list(lon = z$lon, lat = z$lat), z$name, TRUE) }
  save_fogo_legend(data, background)
  write.csv(st_drop_geometry(data$m)[, c("lga", "state", "status", "year_started", "planned_start", "cat")],
            file.path(out_dir, "fogo_map_data.csv"), row.names = FALSE)
  message("Wrote maps to ", normalizePath(out_dir))
  invisible(data)
}

# ---- run with the settings at the top when sourced / run as a script -------------------------------
save_fogo_maps(background = background)

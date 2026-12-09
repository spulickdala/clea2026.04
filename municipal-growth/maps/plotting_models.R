# Static growth map: demographic model vs housing capacity model
#
# Run from the project folder (the one containing model/). Edit the settings, then run the whole script.
# The map is stored in `p` and drawn in the plot pane; set `file` to save it to maps/output/.

library(readxl)
library(sf)
library(ggplot2)

# ---- Settings ---------------------------------------------------------------

model <- "housing capacity"     # "demographic", "housing capacity" or "difference" (housing minus demographic)
level <- "LGA"                  # "LGA", "SA4", "GCCSA", "State", "C&I region" or "Health region"

from_year <- "2026-27"          # growth is population(to_year) / population(from_year) - 1
to_year   <- "2027-28"          # years run from 2024-25 (base) to 2029-30. For one year of growth use e.g. 2026-27 and 2027-28

zoom_level <- "C&I region"#"State"           # zoom to the areas where this column is one of zoom_to
zoom_to    <- c("WA Metro")              # e.g. c("Queensland", "New South Wales"). NULL shows all of Australia

show_labels  <- FALSE           # print the growth rate on each area (best with zoom_to set, or all LGAs get crowded)
label_digits <- 1
show_legend  <- FALSE

file        <- "wa_lga_homes.png"             # e.g. "SA4_housing.png"; NULL just draws the map
legend_file <- NULL#"legend_homes.png"             # e.g. "legend.png"
font        <- "Public Sans"

# Low growth to high growth, middle colour = zero growth
colours <- c("#A4A4A4", "#B9B9B9", "#CFCFCF", "#E5E5E5", "#FCFCFC", "#C6D0DC", "#90A6BD", "#505C88", "#001C55")
context_colour <- "#f2f2f2"     # areas outside the zoom
simplify_m <- 50               # boundary smoothness in metres: smaller is smoother but slower (try 50 when zoomed in)


# ---- Data -------------------------------------------------------------------

xlsx <- "model/261116 CLEA2026-04 Muni + Dwelling Growth Benchmark.xlsx"
shapefile <- "data/shapefiles/LGA_2026_AUST_SHP_GDA2020/LGA_2026_AUST_GDA2020.shp"
years <- c("2024-25", "2025-26", "2026-27", "2027-28", "2028-29", "2029-30")

# Demographic model (sheet 3G): one row per LGA, with its regions and population at the end of each year
demographic <- as.data.frame(read_excel(xlsx, sheet = "3G Muni LGA results", range = "B5:N553"))
names(demographic) <- c("code", "name", "State", "SA4", "GCCSA", "C&I region", "Health region",
                        paste("demographic", years))
demographic$code <- as.character(demographic$code)

# Housing capacity model (sheet 3K): the same LGAs in the same order
housing <- as.data.frame(read_excel(xlsx, sheet = "3K Option 3", range = "DF5:DK553"))
names(housing) <- paste("housing", years)

lgas <- cbind(demographic, housing)
lgas$LGA <- lgas$code           # "LGA" level: each LGA is its own area

# Population at the two ends of the period, for each model
lgas$demo_from    <- lgas[[paste("demographic", from_year)]]
lgas$demo_to      <- lgas[[paste("demographic", to_year)]]
lgas$housing_from <- lgas[[paste("housing", from_year)]]
lgas$housing_to   <- lgas[[paste("housing", to_year)]]

# Add up the LGAs in each area, then take the growth
lgas$area <- lgas[[level]]
regions <- aggregate(cbind(demo_from, demo_to, housing_from, housing_to) ~ area, data = lgas, FUN = sum)
regions$demographic <- regions$demo_to / regions$demo_from - 1
regions$housing     <- regions$housing_to / regions$housing_from - 1
regions$difference  <- regions$housing - regions$demographic

# The value being mapped
regions$value <- switch(model,
                        "demographic" = regions$demographic,
                        "housing capacity" = regions$housing,
                        "difference" = regions$difference)

# Areas outside the zoom are greyed out
lgas$in_zoom <- if (is.null(zoom_to)) TRUE else lgas[[zoom_level]] %in% zoom_to
regions$in_zoom <- tapply(lgas$in_zoom, lgas$area, any)[regions$area]
regions$value[!regions$in_zoom] <- NA


# ---- Colour scale -----------------------------------------------------------

# Set from all LGAs in Australia, so a colour means the same growth on every map. The top 2% of
# values are capped so a few tiny LGAs don't wash out the rest.
lga_growth <- switch(model,
                     "demographic" = lgas$demo_to / lgas$demo_from - 1,
                     "housing capacity" = lgas$housing_to / lgas$housing_from - 1,
                     "difference" = lgas$housing_to / lgas$housing_from - lgas$demo_to / lgas$demo_from)
limit <- quantile(abs(lga_growth), 0.98, na.rm = TRUE)

if (model == "difference") {
  label_fn <- function(x) sprintf(paste0("%.", label_digits, "f pp"), 100 * x)
} else {
  label_fn <- scales::label_percent(accuracy = 10^-label_digits)
}


# ---- Boundaries -------------------------------------------------------------

lga_shapes <- st_read(shapefile, quiet = TRUE)
lga_shapes <- lga_shapes[!st_is_empty(lga_shapes), ]
lga_shapes <- st_transform(lga_shapes, 3577)
lga_shapes <- st_make_valid(lga_shapes)
lga_shapes <- st_simplify(lga_shapes, preserveTopology = TRUE, dTolerance = simplify_m)

# Give each LGA its area, then merge the LGAs of each area into one shape
lga_shapes$area <- lgas$area[match(lga_shapes$LGA_CODE26, lgas$code)]
lga_shapes <- lga_shapes[!is.na(lga_shapes$area), ]
area_shapes <- aggregate(lga_shapes["LGA_CODE26"], by = list(area = lga_shapes$area), FUN = length)
area_shapes <- merge(area_shapes, regions[c("area", "value", "in_zoom")], by = "area")

# The part of the map to show: the zoomed areas plus a margin, or all of Australia
if (is.null(zoom_to)) {
  australia <- st_as_sfc(st_bbox(c(xmin = 112, xmax = 154.5, ymin = -44, ymax = -9.5), crs = 4326))
  view <- st_bbox(st_transform(australia, 3577))
} else {
  view <- st_bbox(area_shapes[area_shapes$in_zoom, ])
  pad <- 0.1 * max(view["xmax"] - view["xmin"], view["ymax"] - view["ymin"])
  view <- c(xmin = view[["xmin"]] - pad, ymin = view[["ymin"]] - pad, xmax = view[["xmax"]] + pad, ymax = view[["ymax"]] + pad)
}


# ---- Map --------------------------------------------------------------------

p <- ggplot(area_shapes) +
  geom_sf(aes(fill = value), colour = "#fcfcfb", linewidth = 0.1) +
  scale_fill_gradientn(colours = colours, limits = c(-limit, limit), oob = scales::squish,
                       labels = label_fn, na.value = context_colour, name = NULL) +
  coord_sf(xlim = c(view[["xmin"]], view[["xmax"]]), ylim = c(view[["ymin"]], view[["ymax"]]), datum = NA) +
  theme_void(base_size = 13, base_family = font) +
  theme(legend.position = "bottom", legend.key.width = unit(1.2, "cm"), legend.key.height = unit(0.4, "cm"),
        plot.margin = margin(8, 8, 8, 8),
        plot.background = element_rect(fill = "transparent", colour = NA),
        panel.background = element_rect(fill = "transparent", colour = NA),
        legend.background = element_rect(fill = "transparent", colour = NA))

if (show_labels) {
  labelled <- area_shapes[area_shapes$in_zoom, ]
  labelled$label <- label_fn(labelled$value)
  labelled$label_colour <- ifelse(labelled$value > 0.6 * limit, "white", "#2b2b29")   # white on the dark fills
  label_points <- suppressWarnings(st_point_on_surface(labelled))
  p <- p +
    geom_sf_text(data = label_points, aes(label = label, colour = label_colour), size = 3, family = font, check_overlap = TRUE) +
    scale_colour_identity()
}


# ---- Save and draw ----------------------------------------------------------

dir.create("maps/output", showWarnings = FALSE)

if (!is.null(legend_file)) {
  # the legend on its own: pull it out of the plot
  grobs <- ggplotGrob(p)$grobs
  legend <- grobs[[which(sapply(grobs, function(g) grepl("guide-box", g$name)))[1]]]
  ggsave(file.path("maps/output", legend_file), legend, width = 4, height = 0.9, bg = "transparent")
}

if (!show_legend) p <- p + theme(legend.position = "none")
if (!is.null(file)) ggsave(file.path("maps/output", file), p, width = 9, height = 7, dpi = 200, bg = "transparent")

p


# FOGO status choropleth by council, from curve-fitting/latest_FOGO_with_lga.csv.
#   very light grey          = no FOGO at all (no past or announced rollout)
#   descending ramp          = announced FOGO, darkest = soonest, lightest = furthest away
#   very dark blue (4,18,57) = FOGO already in place (a past rollout year is recorded)
# Colour themes (fogo_themes below), picked with theme = "name":
#   blue        default. Blues for announced, very dark navy for in place
#   mandala     Mandala brand: aqua-green for announced, very dark navy for in place
#   signature   lighter than mandala: mid Signature Blue for in place, lighter aqua-green for announced
#   teal_lilac  deep teal for in place, lilac for announced (best with bands = TRUE)
#   progress    one blue hue, light to dark: announced -> in place
# bands = TRUE groups announced years into three colours (first year, next year, later) instead of one per year.
# Councils with a past rollout year count as "in place" even if a later rollout is also announced.
# AREA can also be several states, e.g. "VIC,NSW,SA": one panel cropped to their bounding box, with
# every council inside that box (e.g. southern QLD, ACT) drawn too.
# Exports (any output path) are transparent, map-only PNGs at 600 dpi by default; add dpi=N to change.
# "strict" keeps only the named states (no neighbouring councils). "states" exports every state:
#   Rscript fogo/plot_fogo_status.R states [OUT_DIR] [theme=NAME] [bands] [dpi=N]
# Unincorporated areas have no council: they are drawn unfilled (just the border).
#
# Terminal (from the repo root, or use the full path to this script):
#   Rscript fogo/plot_fogo_status.R                                  # whole of Australia
#   Rscript fogo/plot_fogo_status.R "Greater Sydney"                 # one GCCSA (name or code, e.g. 1GSYD)
#   Rscript fogo/plot_fogo_status.R "Greater Sydney" out.png legend.csv
#   Rscript fogo/plot_fogo_status.R "Greater Sydney" theme=signature bands   # theme=NAME and bands can go anywhere
#
# RStudio / R console:
#   Open this file and click Source, or run source("fogo/plot_fogo_status.R").
#   show_fogo_status()                      # whole map with title and legend in the Plots pane
#   show_fogo_status("Greater Melbourne")
#   show_fogo_status("Greater Melbourne", theme = "signature", bands = TRUE)
#   plot_fogo_status("Greater Sydney", output = "sydney.png", legend_csv = "sydney_legend.csv")
#
# Exports (output = ...) are map only: transparent background, no title, legend or labels.
# The legend is written as a table (category, hex colour, council count, meaning).
# Terminal runs save both to fogo/output/. Requires ggplot2, sf and scales, plus the LGA and GCCSA
# shapefiles in municipal-growth/data/shapefiles.

# ==== SETTINGS: edit these ======================================================================
# Region: "Australia", several states ("VIC, NSW" or "VIC, NSW, SA"), or one GCCSA ("Greater Sydney").
fogo_area   <- "VIC, NSW, SA, TAS"
fogo_strict <- FALSE      # states only: FALSE also draws other councils inside the bounding box
fogo_theme  <- "blue"     # blue, mandala, signature, teal_lilac, progress
fogo_bands  <- FALSE      # TRUE groups announced years into three colours
fogo_dpi    <- 600        # resolution of PNG exports
# Running or sourcing the whole script in R/RStudio draws the map AND saves it.
# Name of the exported file, saved in fogo/output/ (".png" is added; use "name.pdf" for a PDF).
# "" = automatic, e.g. VIC_NSW_SA_FOGO_status.png. The legend table is saved as name_legend.csv.
# For the "states" batch export this becomes a prefix, e.g. name_VIC.png.
fogo_filename <- ""

# Borders. Widths are ggplot linewidths. Set a colour to NULL to use the theme's own colour.
fogo_borders <- list(
  council_width_national = 0.05,   # council lines: Australia and state panels
  council_width_gccsa    = 0.05,   # council lines: a single GCCSA
  outline_width          = 0.1,    # heavier line round each state (or round the GCCSA)
  council_colour_filled  = NULL,   # lines between FOGO / announced councils (theme default: white)
  council_colour_none    = NULL,   # lines between no-FOGO councils (theme default: soft grey)
  outline_colour         = NULL    # state / GCCSA outline (theme default: navy)
)
# ================================================================================================

fogo_csv <- file.path("curve-fitting", "latest_FOGO_with_lga.csv")

fogo_dir <- local({
  paths <- lapply(sys.frames(), function(frame) get0("ofile", envir = frame, inherits = FALSE))
  cli <- sub("^--file=", "", grep("^--file=", commandArgs(), value = TRUE))
  script_paths <- c(rev(unlist(paths)), cli)
  candidates <- c(dirname(script_paths), getwd(), file.path(getwd(), "fogo"))
  matches <- candidates[file.exists(file.path(candidates, fogo_csv))]
  if (!length(matches)) stop("Could not find ", fogo_csv, ". Source the saved script from the fogo folder.")
  normalizePath(matches[1], mustWork = TRUE)
})

fogo_shapefile_dir <- file.path(fogo_dir, "..", "municipal-growth", "data", "shapefiles")
fogo_lga_boundaries <- file.path(fogo_shapefile_dir, "LGA_2026_AUST_SHP_GDA2020", "LGA_2026_AUST_GDA2020.shp")
fogo_gccsa_boundaries <- file.path(fogo_shapefile_dir, "GCCSA_2021_AUST_SHP_GDA2020", "GCCSA_2021_AUST_GDA2020.shp")

# ---- colour themes ----------------------------------------------------------------------------
# current   = FOGO in place (the same dark navy, RGB 4, 18, 57, in every theme)
# announced = ramp from the soonest announced year to the furthest (3 stops are fine)
# none      = no FOGO at all
# border_none / border_filled = council lines: soft grey around no-FOGO councils, white around coloured ones
# outline   = heavier line round each state (whole map) or round the GCCSA (GCCSA maps), drawn over a
#             wider white halo line so it stays crisp on dark fills
fogo_themes <- list(
  blue = list(
    current = grDevices::rgb(4, 18, 57, maxColorValue = 255),
    announced = c("#08519C", "#A9C8E4"),             # blues from the waste maps (pale end kept clear of the grey)
    none = "#F7F7F7", border_none = grDevices::rgb(4, 18, 57, maxColorValue = 255),#"#C9CDD2", 
    border_filled = "#FFFFFF", outline = "#2A3A5C", halo = "#FFFFFF",
    subtitle = "Darker blue = FOGO announced sooner; darkest = FOGO already in place"),
  mandala = list(
    # Mandala theme colours: Signature Blue (darkest shade) for in place; shades of Aqua for announced;
    # Grey (lighter 60%) for none. Green vs navy stays distinct under colour-blind simulation.
    current = grDevices::rgb(4, 18, 57, maxColorValue = 255),
    announced = c("#1E6B55", "#3F9A7C", "#9FD6BF"),  # deep aqua-green -> pale; borders carry the palest steps
    none = "#F7F7F7", border_none = "#C9CDD2", border_filled = "#FFFFFF", outline = "#2A3A5C", halo = "#FFFFFF",
    subtitle = "Darker green = FOGO announced sooner; navy = FOGO already in place"),
  signature = list(
    # Lighter than "mandala": in place is a mid Signature Blue, announced a lighter aqua-green ramp.
    current = "#3050B0",
    announced = c("#33936F", "#62B898", "#A6DAC4"),
    none = "#F7F7F7", border_none = "#C9CDD2", border_filled = "#FFFFFF", outline = "#2A3A5C", halo = "#FFFFFF",
    subtitle = "Darker green = FOGO announced sooner; blue = FOGO already in place"),
  teal_lilac = list(
    # Deep turquoise (Dark Turquoise, darker 25%) for in place; Lilac shades for announced.
    # Works best with bands = TRUE: the darkest lilac and the teal are the closest pair.
    current = "#175B6C",
    announced = c("#5A66BE", "#8892D5", "#B9BFEB"),
    none = "#F7F7F7", border_none = "#C9CDD2", border_filled = "#FFFFFF", outline = "#2A3A5C", halo = "#FFFFFF",
    subtitle = "Darker lilac = FOGO announced sooner; deep teal = FOGO already in place"),
  progress = list(
    # One hue, light to dark: none (grey) -> announced (light to mid blue) -> in place (Signature Blue).
    current = grDevices::rgb(4, 18, 57, maxColorValue = 255),#"#0E2471",
    announced = c("#3558C0", "#6284DA", "#9DB2EA"),  # blues, clear of the navy and of the grey
    none = "#E1E3E7", border_none = "#B7BDC6", border_filled = "#FFFFFF", outline = "#2A3A5C", halo = "#FFFFFF",
    subtitle = "The darker the blue, the further along: darkest = FOGO already in place")
)
get_fogo_theme <- function(theme) {
  if (!theme %in% names(fogo_themes)) stop("Choose a theme: ", paste(names(fogo_themes), collapse = ", "))
  fogo_themes[[theme]]
}

# The FOGO table has 2021 LGA codes; three councils need pointing at the 2026 boundary codes.
lga_code_fixes <- c("Merri-bek|VIC" = "24700",             # was Moreland
                    "East Arnhem|NT" = "71500",            # East Arnhem and Groote Archipelago
                    "Groote Archipelago|NT" = "71700")     #   share one 2021 code

fy_label <- function(y) sprintf("FY%02d-%02d", y %% 100, (y + 1) %% 100)

# Financial year an announced rollout starts in. "FY27-28" -> 2027. Free text is read like this:
# "By June 2027" -> FY26-27; "Mid-2027", "2027" and "2028 (staged)" -> FY starting that year.
announced_start_year <- function(x) {
  x <- trimws(x)
  out <- rep(NA_integer_, length(x))
  has_fy <- grepl("FY[0-9]{2}-[0-9]{2}", x)
  out[has_fy] <- 2000L + as.integer(sub(".*?FY([0-9]{2})-[0-9]{2}.*", "\\1", x[has_fy], perl = TRUE))
  other <- !has_fy & grepl("(19|20)[0-9]{2}", x)
  year <- as.integer(sub(".*?((19|20)[0-9]{2}).*", "\\1", x[other], perl = TRUE))
  year <- ifelse(grepl("^by\\s+(jan|feb|mar|apr|may|jun)", x[other], ignore.case = TRUE), year - 1L, year)
  out[other] <- year
  out
}

read_fogo_status <- function(csv_path, bands = FALSE) {
  d <- read.csv(csv_path, colClasses = "character", na.strings = character(),
                check.names = FALSE, fileEncoding = "UTF-8-BOM")
  need <- c("Council", "State", "Past rollout (FY)", "Announced rollout (FY)", "lga_code")
  if (any(!need %in% names(d))) stop("Missing columns: ", paste(setdiff(need, names(d)), collapse = ", "))
  data <- data.frame(council = trimws(d$Council), state = trimws(d$State),
                     past = trimws(d[["Past rollout (FY)"]]), announced = trimws(d[["Announced rollout (FY)"]]),
                     stringsAsFactors = FALSE)
  data$code <- sub("^LGA", "", trimws(d$lga_code))
  fix <- lga_code_fixes[paste(data$council, data$state, sep = "|")]
  data$code[!is.na(fix)] <- fix[!is.na(fix)]
  data$start <- announced_start_year(data$announced)
  unread <- !nzchar(data$past) & nzchar(data$announced) & is.na(data$start)
  if (any(unread)) {
    warning("No year found in the announced rollout for: ",
            paste0(data$council[unread], " (", data$announced[unread], ")", collapse = "; "))
  }
  data$status <- ifelse(nzchar(data$past), "current", ifelse(!is.na(data$start), "announced", "none"))
  # With bands, years after the first two share one colour ("FY28-29 or later").
  first <- if (bands && any(data$status == "announced")) min(data$start[data$status == "announced"]) else NA_integer_
  later <- !is.na(first) & data$status == "announced" & data$start >= first + 2L
  data$plot_year <- ifelse(data$status == "announced", ifelse(later, first + 2L, data$start), NA_integer_)
  data$category <- ifelse(data$status == "current", "FOGO in place",
                   ifelse(data$status == "announced",
                          trimws(paste("Announced", fy_label(data$plot_year), ifelse(later, "or later", ""))),
                          "No FOGO"))
  data
}

# Blues for each announced year, spaced by how far apart the years are. Built from all councils
# nationally so a year has the same colour on every map.
fogo_palette <- function(data, theme) {
  announced <- data[data$status == "announced", ]
  years <- sort(unique(announced$plot_year))
  ramp <- grDevices::colorRampPalette(theme$announced, space = "Lab")(101L)
  position <- if (length(years) > 1L) (years - min(years)) / (max(years) - min(years)) else 0
  colours <- setNames(ramp[round(position * 100) + 1L], announced$category[match(years, announced$plot_year)])
  c("FOGO in place" = theme$current, colours, "No FOGO" = theme$none)
}

read_gccsa <- function(shape_path) {
  gccsa <- sf::st_read(shape_path, quiet = TRUE)
  gccsa <- gccsa[!sf::st_is_empty(gccsa) &
                   !grepl("^(No usual address|Migratory|Outside)", gccsa$GCC_NAME21), ]
  sf::st_make_valid(sf::st_transform(gccsa, 3577))
}

# "Australia", or one GCCSA by name or code ("Greater Sydney", "Rest of Vic.", "1GSYD").
resolve_fogo_area <- function(area, gccsa_path) {
  if (tolower(trimws(area)) %in% c("australia", "national", "all")) return(NULL)
  gccsa <- read_gccsa(gccsa_path)
  key <- trimws(toupper(area))
  hit <- which(key == toupper(gccsa$GCC_NAME21) | key == toupper(gccsa$GCC_CODE21))
  if (length(hit) != 1L) {
    stop("Choose \"Australia\" or a GCCSA: ",
         paste0(gccsa$GCC_NAME21, " (", gccsa$GCC_CODE21, ")", collapse = ", "))
  }
  list(gccsa = gccsa, target = gccsa[hit, ])
}

# One or more states, e.g. "VIC,NSW,SA" (also "VIC+NSW+SA"). Returns full state names, or NULL if
# the text is not a list of states.
fogo_states <- c(NSW = "New South Wales", VIC = "Victoria", QLD = "Queensland", SA = "South Australia",
                 WA = "Western Australia", TAS = "Tasmania", NT = "Northern Territory",
                 ACT = "Australian Capital Territory")
parse_fogo_states <- function(area) {
  tokens <- toupper(trimws(strsplit(area, "[,+/&]")[[1]]))
  tokens <- tokens[nzchar(tokens)]
  full <- toupper(unname(fogo_states))
  hit <- ifelse(tokens %in% names(fogo_states), unname(fogo_states[tokens]),
                ifelse(tokens %in% full, unname(fogo_states)[match(tokens, full)], NA))
  if (!length(tokens) || anyNA(hit)) return(NULL)
  unique(hit)
}

# Bounding box (EPSG:3577) of the chosen states, ignoring specks such as Lord Howe Island so they
# do not stretch the frame. Every council inside the box is drawn, whatever its state.
states_bbox <- function(lga, states) {
  parts <- sf::st_cast(sf::st_union(sf::st_geometry(lga[lga$STE_NAME26 %in% states, ])), "POLYGON")
  parts <- parts[as.numeric(sf::st_area(parts)) > 1e8]            # keep pieces over 100 km2
  sf::st_bbox(parts)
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

# Outer boundary of each state (whole-map view) or of the whole area (GCCSA view). The buffer out
# and back closes slivers between neighbouring councils so no stray lines appear.
fogo_outlines <- function(shapes, national) {
  groups <- if (national) split(shapes, shapes$STE_NAME26) else list(shapes)
  parts <- lapply(groups, function(x) {
    sf::st_buffer(sf::st_union(sf::st_buffer(sf::st_geometry(x), 1500)), -1500)
  })
  sf::st_sf(geometry = do.call(c, parts))
}

draw_fogo_map <- function(shapes, palette, theme, title, national, with_text = TRUE, bbox = NULL) {
  shown <- names(palette)[names(palette) %in% shapes$category]   # legend lists only what is on the map
  b <- fogo_borders
  line <- if (national) b$council_width_national else b$council_width_gccsa   # council line width
  outline_width <- b$outline_width
  col_filled <- if (is.null(b$council_colour_filled)) theme$border_filled else b$council_colour_filled
  col_none <- if (is.null(b$council_colour_none)) theme$border_none else b$council_colour_none
  col_outline <- if (is.null(b$outline_colour)) theme$outline else b$outline_colour
  outlines <- fogo_outlines(shapes, national || !is.null(bbox))   # per-state outlines
  p <- ggplot2::ggplot(shapes) +
    # No-FOGO and unincorporated areas get soft grey lines; coloured councils get white lines, which
    # stay visible on the dark fills. A heavier dark outline goes round each state (or the GCCSA).
    ggplot2::geom_sf(data = function(d) d[is.na(d$category) | d$category == "No FOGO", ],
                     ggplot2::aes(fill = category), colour = col_none, linewidth = line) +
    ggplot2::geom_sf(data = function(d) d[!is.na(d$category) & d$category != "No FOGO", ],
                     ggplot2::aes(fill = category), colour = col_filled, linewidth = line) +
    ggplot2::geom_sf(data = outlines, fill = NA, colour = col_outline, linewidth = outline_width) +
    ggplot2::scale_fill_manual(values = palette, breaks = shown, limits = shown,
                               na.value = NA, name = NULL) +
    ggplot2::theme_void(base_size = 12)
  p <- if (!is.null(bbox)) {
    p + ggplot2::coord_sf(xlim = bbox[c("xmin", "xmax")], ylim = bbox[c("ymin", "ymax")],
                          expand = FALSE, datum = NA)
  } else if (national) {
    # Mainland and Tasmania; drops the far offshore territories so the map fills the frame.
    p + ggplot2::coord_sf(xlim = c(112.8, 154), ylim = c(-44.8, -10.4), crs = 3577,
                          default_crs = 4326, expand = FALSE, datum = NA)
  } else {
    p + ggplot2::coord_sf(datum = NA)
  }
  if (with_text) {
    p + ggplot2::labs(title = paste(title, "| FOGO status by council"),
                      subtitle = theme$subtitle,
                      caption = "Announced years are financial years. Unfilled areas have no council.\nSource: latest_FOGO_with_lga.csv.") +
      ggplot2::guides(fill = ggplot2::guide_legend(nrow = 2, byrow = TRUE)) +
      ggplot2::theme(
        plot.title.position = "plot", plot.title = ggplot2::element_text(face = "bold", size = 16),
        plot.subtitle = ggplot2::element_text(colour = "grey35", margin = ggplot2::margin(t = 4, b = 10)),
        legend.position = "bottom", legend.key.size = grid::unit(0.45, "cm"),
        plot.caption = ggplot2::element_text(hjust = 0, colour = "grey40", margin = ggplot2::margin(t = 8)),
        plot.background = ggplot2::element_rect(fill = "white", colour = NA),
        plot.margin = ggplot2::margin(14, 16, 12, 16))
  } else {
    p + ggplot2::theme(legend.position = "none", plot.margin = ggplot2::margin(),
                       plot.background = ggplot2::element_rect(fill = NA, colour = NA),
                       panel.background = ggplot2::element_rect(fill = NA, colour = NA),
                       legend.background = ggplot2::element_rect(fill = NA, colour = NA))
  }
}

fogo_legend_table <- function(palette, shapes) {
  counts <- table(factor(shapes$category, levels = names(palette)))
  meaning <- ifelse(names(palette) == "FOGO in place", "Past rollout year recorded: FOGO service running",
             ifelse(names(palette) == "No FOGO", "No past or announced FOGO rollout",
                    paste0("Announced rollout starting ", sub("^Announced ", "", names(palette)))))
  table <- data.frame(category = names(palette), hex_colour = unname(palette),
                      councils = as.integer(counts), meaning = meaning, stringsAsFactors = FALSE)
  table[table$councils > 0L, ]
}

plot_fogo_status <- function(area = fogo_area, output = NULL, csv_path = file.path(fogo_dir, fogo_csv),
                             lga_path = fogo_lga_boundaries, gccsa_path = fogo_gccsa_boundaries,
                             legend_csv = NULL, with_text = is.null(output), theme = fogo_theme, bands = fogo_bands,
                             strict = fogo_strict, dpi = fogo_dpi) {
  theme <- get_fogo_theme(theme)
  format <- if (is.null(output)) "" else tolower(tools::file_ext(output))
  if (!is.null(output) && !format %in% c("png", "pdf")) stop("Use a .png or .pdf output path.")
  if (!is.null(legend_csv) && tolower(tools::file_ext(legend_csv)) != "csv") {
    stop("Use a .csv path for the legend table.")
  }
  data <- read_fogo_status(csv_path, bands)
  if (anyDuplicated(data$code)) stop("Duplicate LGA codes: ", paste(unique(data$code[duplicated(data$code)]), collapse = ", "))
  palette <- fogo_palette(data, theme)

  states <- parse_fogo_states(area)
  resolved <- if (is.null(states)) resolve_fogo_area(area, gccsa_path) else NULL
  national <- is.null(resolved)
  lga <- sf::st_read(lga_path, quiet = TRUE)
  lga <- lga[!sf::st_is_empty(lga) & !grepl("(?i)no usual address|migratory|outside", lga$LGA_NAME26, perl = TRUE), ]
  lga <- sf::st_make_valid(sf::st_transform(lga, 3577))
  bbox <- NULL
  if (!is.null(states)) {
    label <- paste(names(fogo_states)[match(states, fogo_states)], collapse = ", ")
    bbox <- states_bbox(lga, states)
    in_box <- sf::st_intersects(lga, sf::st_as_sfc(bbox), sparse = FALSE)[, 1]   # selected states + neighbours
    if (strict) in_box <- in_box & lga$STE_NAME26 %in% states      # only the named states
    shapes <- sf::st_simplify(lga[in_box, ], preserveTopology = TRUE, dTolerance = 500)
  } else if (national) {
    label <- "Australia"
    shapes <- sf::st_simplify(lga, preserveTopology = TRUE, dTolerance = 500)
  } else {
    label <- resolved$target$GCC_NAME21
    lookup <- lga_to_gccsa(lga, resolved$gccsa)
    shapes <- lga[lga$LGA_CODE26 %in% lookup$LGA_CODE26[lookup$GCC_CODE21 == resolved$target$GCC_CODE21], ]
    if (!nrow(shapes)) stop("No LGA boundaries found for ", label)
    shapes <- sf::st_simplify(shapes, preserveTopology = TRUE, dTolerance = 25)
  }
  if (any(!data$code %in% lga$LGA_CODE26)) {
    warning("No boundary for: ", paste(data$council[!data$code %in% lga$LGA_CODE26], collapse = ", "))
  }
  shapes$category <- data$category[match(shapes$LGA_CODE26, data$code)]   # NA = unincorporated, left unfilled

  plot <- draw_fogo_map(shapes, palette, theme, label, national, with_text, bbox)
  if (!is.null(output)) {
    dir.create(dirname(output), recursive = TRUE, showWarnings = FALSE)
    if (format == "pdf") {
      grDevices::pdf(output, width = 10, height = 8, bg = "transparent",
                     title = paste(label, "FOGO status"))
      print(plot)
      grDevices::dev.off()
    } else {
      ggplot2::ggsave(output, plot, width = 10, height = 8, dpi = dpi, bg = "transparent")
    }
  }
  if (!is.null(legend_csv)) {
    dir.create(dirname(legend_csv), recursive = TRUE, showWarnings = FALSE)
    write.csv(fogo_legend_table(palette, shapes), legend_csv, row.names = FALSE)
  }
  invisible(plot)
}

# One transparent, map-only PNG (plus legend CSV) per state, e.g. for dropping into slides.
export_fogo_states <- function(out_dir = file.path(fogo_dir, "output", "state_exports"),
                               states = names(fogo_states), theme = fogo_theme, bands = fogo_bands, dpi = fogo_dpi) {
  for (st in states) {
    base <- file.path(out_dir, paste0(if (nzchar(fogo_filename)) paste0(sub("\\.(png|pdf)$", "", fogo_filename), "_") , st, if (!nzchar(fogo_filename)) "_FOGO_status", if (theme != "blue") paste0("_", theme),
                                      if (bands) "_bands"))
    plot_fogo_status(st, paste0(base, ".png"), legend_csv = paste0(base, "_legend.csv"),
                     theme = theme, bands = bands, strict = TRUE, dpi = dpi)
    message("Saved ", base, ".png")
  }
  invisible(out_dir)
}

# Where an export goes: fogo/output/<fogo_filename>, or an automatic name when fogo_filename is "".
fogo_output_path <- function(area = fogo_area, theme = fogo_theme, bands = fogo_bands) {
  if (nzchar(fogo_filename)) {
    file.path(fogo_dir, "output",
              if (grepl("\\.(png|pdf)$", fogo_filename, ignore.case = TRUE)) fogo_filename else paste0(fogo_filename, ".png"))
  } else {
    file.path(fogo_dir, "output", paste0(gsub("[^A-Za-z0-9]+", "_", area), "_FOGO_status",
                                          if (theme != "blue") paste0("_", theme),
                                          if (bands) "_bands", ".png"))
  }
}

# Transparent map-only export plus legend table, using the settings at the top. Works from R or RStudio.
save_fogo_status <- function(area = fogo_area, output = fogo_output_path(area, theme, bands),
                             theme = fogo_theme, bands = fogo_bands, strict = fogo_strict, dpi = fogo_dpi) {
  legend_csv <- sub("\\.(png|pdf)$", "_legend.csv", output, ignore.case = TRUE)
  plot_fogo_status(area, output, legend_csv = legend_csv, theme = theme, bands = bands,
                   strict = strict, dpi = dpi)
  message("Saved ", normalizePath(output))
  message("Saved ", normalizePath(legend_csv))
  invisible(output)
}

show_fogo_status <- function(area = fogo_area, theme = fogo_theme, bands = fogo_bands, strict = fogo_strict) {
  plot <- plot_fogo_status(area, theme = theme, bands = bands, strict = strict)
  print(plot)
  invisible(plot)
}

if (interactive()) {
  show_fogo_status()
  save_fogo_status()                               # always exports too (name from fogo_filename, or automatic)
} else if (sys.nframe() == 0L) {
  args <- commandArgs(trailingOnly = TRUE)
  theme_arg <- grep("^theme=", args, value = TRUE)
  theme <- if (length(theme_arg)) sub("^theme=", "", theme_arg[1]) else fogo_theme
  bands <- fogo_bands || "bands" %in% args
  strict <- fogo_strict || "strict" %in% args
  dpi_arg <- grep("^dpi=", args, value = TRUE)
  dpi <- if (length(dpi_arg)) as.numeric(sub("^dpi=", "", dpi_arg[1])) else fogo_dpi
  args <- setdiff(args, c(theme_arg, "bands", "strict", dpi_arg))
  if (length(args) && tolower(args[1]) == "states") {      # every state, one file each
    export_fogo_states(if (length(args) >= 2L) args[2] else file.path(fogo_dir, "output", "state_exports"),
                       theme = theme, bands = bands, dpi = dpi)
    quit(save = "no")
  }
  if (length(args) > 3L) stop("Usage: Rscript plot_fogo_status.R [AREA] [OUTPUT.png or .pdf] [LEGEND.csv] [theme=NAME] [bands] [strict] [dpi=N]")
  area <- if (length(args)) args[1] else fogo_area
  output <- if (length(args) >= 2L) args[2] else fogo_output_path(area, theme, bands)
  legend_csv <- if (length(args) == 3L) args[3] else sub("\\.(png|pdf)$", "_legend.csv", output, ignore.case = TRUE)
  plot_fogo_status(area, output, legend_csv = legend_csv, theme = theme, bands = bands,
                    strict = strict, dpi = dpi)
  message("Saved ", normalizePath(output))
  message("Saved ", normalizePath(legend_csv))
}

# show_fogo_status("VIC, NSW, SA")   # uncomment to preview in an R session

# =============================================================================
# Population growth dashboard: results workbook only
# =============================================================================
#
# Shows the two methods' LGA results (Linear growth, Hybrid) from
# "20261103 CLEA2026.04 - Muni Growth Benchmarks v3.xlsx" at any resolution
# (State, GCCSA, Cleanaway regions, SA4, LGA). No modelling happens here: areas above
# LGA are sums of the LGA results, using the region columns in the results sheets.
# Populations come from the results sheets; the growth components (natural increase,
# net internal and net overseas migration) come from the model sheets. The only other
# input is the LGA boundary file, for the maps.
#
# The base year is 2024-25 (GCCSA-adjusted ERP at 30 June 2025), so growth is shown
# from 2025-26 onwards. Hovering over the map shows an area's population, growth and
# approximate growth components.
#
# Run from the project folder, in R:   shiny::runApp(shiny::shinyAppFile("dashboards/results_app.R"))
# Needs shiny, ggplot2, sf, readxl. The first map takes about 20 seconds to draw.


# ---- Settings ---------------------------------------------------------------

# Paths are found from the project folder (the one containing model/), wherever R was started.
project_root <- local({
  d <- normalizePath(getwd())
  while (!dir.exists(file.path(d, "model")) && dirname(d) != d) d <- dirname(d)
  d
})
results_xlsx <- file.path(project_root, "model", "20261103 CLEA2026.04 - Muni Growth Benchmarks v3.xlsx")
lga_shp <- file.path(project_root, "data", "shapefiles", "LGA_2026_AUST_SHP_GDA2020", "LGA_2026_AUST_GDA2020.shp")

# Method name -> results sheet, in the order shown. Colours are fixed per method.
SHEETS <- c("1. Linear growth" = "1.3 Results",
            "3. Hybrid" = "3.3 Results")
METHODS <- names(SHEETS)
METHOD_COLOURS <- setNames(c("#1baf7a", "#2a78d6"), METHODS)

# Model sheets holding the components. Each year is a block of columns starting at
# column T (20), 10 columns apart; offsets within a block are checked against the
# header text in row 12 when read. LGA rows are 13 to 560 (row 561 is Australia).
MODEL_BLOCKS <- 20 + 10 * (0:4)
MODELS <- list(
  "1. Linear growth" = list(sheet = "1.2 Model", offset = c(start = 0, nat = 2, int = 4, adj = 5, nom = 6, end = 7),
                            header = c("Start population", "Natural increase", "Net internal migration",
                                       "Adjusted population", "Net overseas migration", "Total population")),
  "3. Hybrid" = list(sheet = "3.1 Model", offset = c(start = 0, nat = 2, int = 5, adj = 6, nom = 7, end = 8),
                     header = c("Start population", "Natural increase (linear trend)", "Net internal migration",
                                "Adjusted population", "Net overseas migration", "Total population")))

# Resolution -> region column in the results sheets
LEVELS <- c("State" = "State", "GCCSA" = "GCCSA", "Cleanaway solids region" = "Cleanaway solids region",
            "Cleanaway technical services region" = "Cleanaway technical services region",
            "SA4" = "SA4", "LGA" = "LGA code (2025)")


# ---- Results ----------------------------------------------------------------

# One results sheet: the header row is the row whose column B reads "LGA code (2025)";
# below it, one row per LGA. Keeps the region columns and the "ERP <year>" columns.
read_results <- function(sheet) {
  m <- as.matrix(readxl::read_excel(results_xlsx, sheet = sheet, range = "A10:AZ559", col_names = FALSE,
                                    col_types = "text", .name_repair = "minimal"))
  hdr <- which(m[, 2] %in% "LGA code (2025)")[1]
  if (is.na(hdr)) stop("No 'LGA code (2025)' header in column B of '", sheet, "'")
  names_row <- m[hdr, ]
  rows <- m[(hdr + 1):nrow(m), , drop = FALSE]
  rows <- rows[grepl("^[0-9]+$", trimws(rows[, 2])), , drop = FALSE]  # LGA rows only
  keep <- c("LGA code (2025)", "LGA name (2025)", unname(LEVELS[1:5]))
  out <- as.data.frame(rows[, match(keep, names_row)], stringsAsFactors = FALSE)
  names(out) <- keep
  erp <- which(grepl("^ERP [0-9]{4}-[0-9]{2}$", names_row))
  for (j in erp) out[[sub("ERP ", "", names_row[j])]] <- as.numeric(rows[, j])
  years <- sub("ERP ", "", names_row[erp])
  if (anyNA(out[years])) stop("Blank or error values in '", sheet, "'")
  message(sheet, ": ", nrow(out), " LGAs, ", paste(range(years), collapse = " to "))
  out
}

lga_results <- lapply(SHEETS, read_results)
lgas <- lga_results[[1]][c("LGA code (2025)", "LGA name (2025)", unname(LEVELS[1:5]))]

# Extra resolution: Cleanaway solids regions with the sub-Metro regions merged, i.e.
# "QLD Metro" = QLD Metro South East + QLD Metro Remaining, "VIC Metro" = VIC Metro North +
# VIC Metro South. Every other solids region is unchanged. Added as a column on the LGA
# tables, so it flows through growth, shapes and the dashboard like the other resolutions.
MERGED_LEVEL <- "Cleanaway solids region (Metro merged)"
METRO_MERGE <- c("QLD Metro South East" = "QLD Metro", "QLD Metro Remaining" = "QLD Metro",
                 "VIC Metro North" = "VIC Metro", "VIC Metro South" = "VIC Metro")
add_merged_level <- function(d) {
  s <- d[["Cleanaway solids region"]]
  hit <- s %in% names(METRO_MERGE)
  s[hit] <- unname(METRO_MERGE[s[hit]])
  d[[MERGED_LEVEL]] <- s
  d
}
lga_results <- lapply(lga_results, add_merged_level)
lgas <- add_merged_level(lgas)
LEVELS <- append(LEVELS, setNames(MERGED_LEVEL, MERGED_LEVEL), after = 3)  # after the solids region
proj_years <- Reduce(intersect, lapply(lga_results, function(d) grep("^[0-9]{4}-[0-9]{2}$", names(d), value = TRUE)))
y1 <- as.integer(substr(proj_years[1], 1, 4))
base_year <- sprintf("%d-%02d", y1 - 1, y1 %% 100)  # 2024-25: the year before the first projection
years <- c(base_year, proj_years)

# Components from a model sheet, one row per LGA and projected year:
#   start + natural increase + net internal + net overseas + calibration = end,
# where calibration = adjusted population - (start + natural increase + net internal),
# i.e. the GCCSA scaling. Header text is asserted so a layout change fails loudly.
read_components <- function(method) {
  spec <- MODELS[[method]]
  m <- as.matrix(readxl::read_excel(results_xlsx, sheet = spec$sheet, range = "A11:BQ560", col_names = FALSE,
                                    col_types = "text", .name_repair = "minimal"))
  m <- m[grepl("^[0-9]+$", trimws(m[, 2])) | seq_len(nrow(m)) <= 2, , drop = FALSE]  # header rows + LGA rows
  if (!grepl("^Adjusted ERP 30 June", m[2, 10])) stop("Unexpected column J header in '", spec$sheet, "'")
  rows <- m[-(1:2), , drop = FALSE]
  num <- function(j) as.numeric(rows[, j])
  do.call(rbind, lapply(seq_along(MODEL_BLOCKS), function(b) {
    st <- MODEL_BLOCKS[b]
    if (!isTRUE(trimws(m[1, st]) == proj_years[b]))
      stop("'", spec$sheet, "' column ", st, " is '", m[1, st], "', expected year ", proj_years[b])
    for (k in seq_along(spec$offset))
      if (!isTRUE(trimws(m[2, st + spec$offset[[k]]]) == spec$header[k]))
        stop("'", spec$sheet, "' column ", st + spec$offset[[k]], " header is '", m[2, st + spec$offset[[k]]],
             "', expected '", spec$header[k], "'")
    d <- data.frame(code = trimws(rows[, 2]), year = proj_years[b], start = num(st + spec$offset[["start"]]),
                    nat = num(st + spec$offset[["nat"]]), int = num(st + spec$offset[["int"]]),
                    nom = num(st + spec$offset[["nom"]]), end = num(st + spec$offset[["end"]]))
    d$cal <- num(st + spec$offset[["adj"]]) - (d$start + d$nat + d$int)
    d
  }))
}

# One long table per method: LGA code, year, start, components, calibration, end population
components <- lapply(setNames(METHODS, METHODS), read_components)

# Startup checks: model-sheet end populations equal the results sheets, and the pieces add up
for (m in METHODS) {
  cmp <- components[[m]]
  res <- lga_results[[m]]
  idx <- match(cmp$code, res[["LGA code (2025)"]])
  if (anyNA(idx) || nrow(cmp) != length(proj_years) * nrow(res)) stop("LGAs differ between model and results sheets for ", m)
  res_pop <- mapply(function(i, y) res[[y]][i], idx, cmp$year)
  if (max(abs(cmp$end - res_pop)) > 1e-6) stop("Model end population differs from results sheet for ", m)
  if (max(abs(cmp$start + cmp$nat + cmp$int + cmp$nom + cmp$cal - cmp$end)) > 1e-6) stop("Components do not add up for ", m)
  message(m, ": model sheet reconciles with results (", nrow(res), " LGAs)")
  # Base-year population = first year's start population
  first <- cmp[cmp$year == proj_years[1], ]
  lga_results[[m]][[base_year]] <- first$start[match(res[["LGA code (2025)"]], first$code)]
}

# Population, growth and components for every method, resolution, area and year, stacked.
#   growth_annual     = population / previous year's population - 1
#   growth_cumulative = population / base-year population - 1
#   nat, int, nom     = natural increase, net internal and net overseas migration (persons) in the year
#   cnat, cint, cnom  = the same, summed from the first projected year to this year
#   start_annual, start_cum = population at the start of the year / of the period (base year)
# Areas above LGA level are summed first, then growth is calculated.
growth <- do.call(rbind, lapply(names(LEVELS), function(level) do.call(rbind, lapply(METHODS, function(m) {
  d <- lga_results[[m]]
  key <- LEVELS[[level]]
  cmp <- components[[m]]
  long <- data.frame(code = rep(d[["LGA code (2025)"]], length(years)), year = rep(years, each = nrow(d)),
                     population = unlist(d[years], use.names = FALSE))
  long <- merge(long, cmp[c("code", "year", "nat", "int", "nom")], by = c("code", "year"), all.x = TRUE, sort = FALSE)
  long <- long[order(long$code, long$year), ]
  for (v in c("nat", "int", "nom"))
    long[[paste0("c", v)]] <- ave(ifelse(is.na(long[[v]]), 0, long[[v]]), long$code, FUN = cumsum)
  long$area <- d[[key]][match(long$code, d[["LGA code (2025)"]])]
  vars <- c("population", "nat", "int", "nom", "cnat", "cint", "cnom")
  agg <- aggregate(long[vars], by = long[c("area", "year")], FUN = sum)
  agg <- agg[order(agg$area, agg$year), ]
  agg$name <- if (level == "LGA") d[["LGA name (2025)"]][match(agg$area, d[[key]])] else agg$area
  prev <- ave(agg$population, agg$area, FUN = function(p) c(NA, head(p, -1)))
  base <- agg$population[agg$year == base_year][match(agg$area, agg$area[agg$year == base_year])]
  agg$growth_annual <- agg$population / prev - 1
  agg$growth_cumulative <- agg$population / base - 1
  agg$start_annual <- prev
  agg$start_cum <- base
  cbind(level = level, method = m, agg)
}))))
shown_years <- years[-1]

# State(s) each area sits in, for the state filter
area_states <- do.call(rbind, lapply(names(LEVELS), function(level)
  unique(data.frame(level = level, area = lgas[[LEVELS[[level]]]], state = lgas$State))))
areas_in <- function(level, states) {
  a <- area_states[area_states$level == level, ]
  if (length(states)) a <- a[a$state %in% states, ]
  unique(a$area)
}

MEASURES <- setNames(c("growth_annual", "growth_cumulative"), c("Annual growth", paste("Growth since", base_year)))
pct <- function(x, digits = 1) ifelse(is.na(x), "", sprintf(paste0("%+.", digits, "f%%"), 100 * x))


# ---- Map shapes -------------------------------------------------------------

# LGA shapes keyed by code, projected to Australian Albers (metres) and simplified to
# ~500 m. Each resolution's shapes are merged from them once per session.
.geom <- new.env()
area_geometry <- function(level) {
  if (is.null(.geom$lga)) {
    g <- sf::st_read(lga_shp, quiet = TRUE)
    g <- g[!sf::st_is_empty(g), c("LGA_CODE26", "geometry")]
    g <- sf::st_simplify(sf::st_make_valid(sf::st_transform(g, 3577)), preserveTopology = TRUE, dTolerance = 500)
    missing <- setdiff(lgas[["LGA code (2025)"]], g$LGA_CODE26)
    if (length(missing)) warning("No boundary for LGA code(s): ", paste(missing, collapse = ", "))
    .geom$lga <- g
  }
  if (is.null(.geom[[level]])) {
    g <- .geom$lga
    key <- LEVELS[[level]]
    g$area <- lgas[[key]][match(g$LGA_CODE26, lgas[["LGA code (2025)"]])]
    g <- g[!is.na(g$area), ]
    if (level != "LGA") {
      geom <- sf::st_geometry(g)
      parts <- split(seq_along(geom), g$area)
      g <- sf::st_sf(area = names(parts), geometry = do.call(c, lapply(parts, function(i) sf::st_union(geom[i]))))
    }
    .geom[[level]] <- g[c("area", "geometry")]
  }
  .geom[[level]]
}


# ---- Charts -----------------------------------------------------------------

# Choropleth of growth for one method and year. `lim` is shared by all methods, so the
# same shade means the same growth whichever method is shown.
# Areas whose value is NA (greyed out as too small) are drawn grey, outside the scale.
growth_map <- function(tab, level, states, lim, caption = NULL) {
  g <- merge(area_geometry(level), tab[c("area", "value")], by = "area")
  if (length(states)) {
    g <- g[g$area %in% areas_in(level, states), ]
    bbox <- sf::st_bbox(g)
  } else {
    # Mainland + Tasmania; leaves Christmas, Cocos and Norfolk islands out of view
    bbox <- sf::st_bbox(sf::st_transform(sf::st_as_sfc(sf::st_bbox(
      c(xmin = 112, xmax = 154.5, ymin = -44, ymax = -9.5), crs = 4326)), 3577))
  }
  ggplot2::ggplot(g) +
    ggplot2::geom_sf(ggplot2::aes(fill = value), colour = "#fcfcfb", linewidth = 0.1) +
    ggplot2::scale_fill_gradient2(low = "#c43c3b", mid = "#f0efec", high = "#184f95", midpoint = 0,
                                  limits = lim, oob = scales::squish, labels = function(x) pct(x), name = NULL,
                                  na.value = "#c3c2b7") +
    ggplot2::coord_sf(xlim = as.numeric(bbox[c("xmin", "xmax")]), ylim = as.numeric(bbox[c("ymin", "ymax")]),
                      datum = NA) +
    ggplot2::labs(caption = caption) +
    ggplot2::theme_void(base_size = 13) +
    ggplot2::theme(legend.position = "right", legend.key.height = ggplot2::unit(1.6, "cm"),
                   plot.caption = ggplot2::element_text(colour = "#5f5e57", hjust = 0),
                   plot.background = ggplot2::element_rect(fill = "#fcfcfb", colour = NA))
}

# Population of one area over time, one line per method; the selected method is drawn
# thicker and on top. Lines are labelled at their right-hand end and in the legend.
area_lines <- function(d, selected, area_name) {
  d <- d[order(d$method == selected), ]
  d$draw_order <- factor(d$method, c(setdiff(METHODS, selected), selected))
  # End labels: methods ending within 0.1% of each other share one label, pushed apart
  # vertically by at least 5% of the y range so they don't overprint
  last <- d[d$year == max(d$year), ]
  last <- last[order(last$population), ]
  last <- last[c(TRUE, diff(last$population) / head(last$population, -1) > 0.001), ]
  last$label <- format(round(last$population), big.mark = ",")
  gap <- 0.05 * diff(range(d$population))
  last$label_y <- last$population
  for (i in seq_len(nrow(last))[-1]) last$label_y[i] <- max(last$population[i], last$label_y[i - 1] + gap)
  ggplot2::ggplot(d, ggplot2::aes(year, population, colour = method, group = draw_order)) +
    ggplot2::geom_line(ggplot2::aes(linewidth = method == selected)) +
    ggplot2::geom_point(size = 2.6, colour = "#fcfcfb") +
    ggplot2::geom_point(size = 1.8) +
    ggplot2::geom_text(data = last, ggplot2::aes(y = label_y, label = label), hjust = -0.15, size = 3.6,
                       colour = "#5f5e57", show.legend = FALSE) +
    ggplot2::scale_colour_manual(values = METHOD_COLOURS, name = NULL,
                                 guide = ggplot2::guide_legend(nrow = 2, byrow = TRUE)) +
    ggplot2::scale_linewidth_manual(values = c("FALSE" = 0.6, "TRUE" = 1.4), guide = "none") +
    ggplot2::scale_y_continuous(labels = function(x) format(x, big.mark = ",", scientific = FALSE)) +
    ggplot2::scale_x_discrete(expand = ggplot2::expansion(add = c(0.3, 1.2))) +
    ggplot2::labs(title = area_name, x = NULL, y = NULL) +
    ggplot2::theme_minimal(base_size = 13) +
    ggplot2::theme(legend.position = "top", legend.justification = "left",
                   panel.grid.minor = ggplot2::element_blank(), panel.grid.major.x = ggplot2::element_blank(),
                   panel.grid.major.y = ggplot2::element_line(colour = "#e6e5e0", linewidth = 0.3),
                   axis.text = ggplot2::element_text(colour = "#5f5e57"),
                   plot.title = ggplot2::element_text(colour = "#2b2b29"),
                   plot.background = ggplot2::element_rect(fill = "#fcfcfb", colour = NA))
}


# ---- App --------------------------------------------------------------------

library(shiny)

ui <- bslib::page_sidebar(
  title = "Population growth benchmarks: results",
  theme = bslib::bs_theme(bg = "#fcfcfb", fg = "#2b2b29", primary = "#2a78d6"),
  sidebar = bslib::sidebar(
    width = 300,
    selectInput("level", "Geographic aggregation", names(LEVELS), selected = "SA4"),
    radioButtons("method", "Forecasting method", METHODS),
    selectInput("year", "Year", shown_years, selected = tail(shown_years, 1)),
    radioButtons("measure", "Map shows", names(MEASURES)),
    selectInput("states", "Zoom to state(s)", sort(unique(lgas$State)), multiple = TRUE),
    checkboxInput("grey_small", "Grey out small areas", FALSE),
    conditionalPanel("input.grey_small",
      numericInput("min_pop", paste0("Population below (", base_year, ")"), value = 5000, min = 0, step = 1000)),
    selectInput("area", "Area for the chart", NULL),
    downloadButton("download", "Download table (CSV)"),
    p(class = "text-muted small mt-2", paste0("Source: ", results_xlsx, ". Base year ", base_year,
                                              "; projections start at ", proj_years[1], "."))
  ),
  bslib::layout_columns(
    col_widths = c(7, 5),
    bslib::card(full_screen = TRUE, bslib::card_header(textOutput("map_header")),
                div(style = "position: relative;",
                    plotOutput("map", height = "560px",
                               hover = hoverOpts("map_hover", delay = 100, delayType = "debounce", nullOutside = TRUE)),
                    uiOutput("map_popup"))),
    bslib::card(full_screen = TRUE, bslib::card_header("Population by method"),
                plotOutput("lines", height = "460px", hover = hoverOpts("lines_hover", nullOutside = TRUE)),
                uiOutput("hover_info"))
  ),
  bslib::card(full_screen = TRUE,
              bslib::card_header(textOutput("table_header")),
              div(style = "max-height: 480px; overflow-y: auto;", tableOutput("table")))
)

server <- function(input, output, session) {
  measure <- reactive(MEASURES[[input$measure]])

  # Areas greyed out: population in the base year below the chosen threshold, under the
  # selected method (the methods differ only slightly in the base year)
  small_areas <- reactive({
    if (!isTRUE(input$grey_small) || is.na(input$min_pop)) return(character(0))
    b <- growth[growth$level == input$level & growth$method == input$method & growth$year == base_year, ]
    b$area[b$population < input$min_pop]
  })
  small_note <- reactive(if (length(small_areas()))
    paste0("Grey: population below ", format(input$min_pop, big.mark = ","), " in ", base_year,
           " (", length(small_areas()), " areas)") else NULL)

  # Rows for the chosen resolution and year, all methods, within the state filter
  selected <- reactive({
    d <- growth[growth$level == input$level & growth$year == input$year, ]
    d[d$area %in% areas_in(input$level, input$states), ]
  })

  # Area picker follows the resolution and state filter; keeps the current area if it's still there
  observe({
    d <- growth[growth$level == input$level & growth$method == METHODS[1] & growth$year == base_year, ]
    d <- d[d$area %in% areas_in(input$level, input$states), ]
    d <- d[order(-d$population), ]
    choices <- setNames(d$area, d$name)
    keep <- isolate(input$area)
    updateSelectInput(session, "area", choices = choices,
                      selected = if (!is.null(keep) && keep %in% choices) keep else choices[1])
  })

  output$map_header <- renderText(paste0(input$measure, ", ", input$year, " - ", input$method, ", by ", input$level))
  output$map <- renderPlot({
    d <- selected()
    d$value <- d[[measure()]]
    d$value[d$area %in% small_areas()] <- NA  # greyed out, and left out of the colour scale
    # Same scale for all methods, capped at the 98th percentile so a few tiny LGAs with
    # extreme growth don't wash out the rest; areas beyond the cap get the end colour
    lim <- quantile(abs(d$value), 0.98, na.rm = TRUE, names = FALSE) * c(-1, 1)
    growth_map(d[d$method == input$method, ], input$level, input$states, lim, small_note())
  }, bg = "#fcfcfb")

  # Pop-up for the area under the mouse. Hover coordinates are in EPSG:3577 metres (the
  # map's CRS), so the area is found by intersecting the point with the drawn geometry.
  output$map_popup <- renderUI({
    h <- input$map_hover
    if (is.null(h) || is.null(h$x) || is.null(h$y)) return(NULL)
    g <- area_geometry(input$level)
    if (length(input$states)) g <- g[g$area %in% areas_in(input$level, input$states), ]
    pt <- sf::st_sfc(sf::st_point(c(h$x, h$y)), crs = 3577)
    hit <- which(lengths(sf::st_intersects(g, pt)) > 0)
    if (!length(hit)) return(NULL)
    area <- g$area[hit[1]]
    r <- growth[growth$level == input$level & growth$method == input$method & growth$area == area &
                  growth$year == input$year, ]
    if (nrow(r) != 1) return(NULL)  # area not found at this level yet (e.g. just after a level change)
    cum <- measure() == "growth_cumulative"
    start <- if (cum) r$start_cum else r$start_annual
    share <- c("Natural increase" = if (cum) r$cnat else r$nat,
               "Net internal migration" = if (cum) r$cint else r$int,
               "Net overseas migration" = if (cum) r$cnom else r$nom) / start

    # Place the box 12 px from the cursor, flipped to the other side near the right and bottom edges
    cx <- h$coords_css$x; cy <- h$coords_css$y
    w <- session$clientData$output_map_width; ht <- session$clientData$output_map_height
    box_w <- 250
    horiz <- if (!is.null(w) && cx + 12 + box_w > w) paste0("right:", round(w - cx + 12), "px;") else paste0("left:", round(cx + 12), "px;")
    vert <- if (!is.null(ht) && cy + 12 + 200 > ht) paste0("bottom:", round(ht - cy + 12), "px;") else paste0("top:", round(cy + 12), "px;")

    tags$div(
      style = paste0("position:absolute;z-index:1000;pointer-events:none;width:", box_w, "px;background:#fff;",
                     "border:1px solid #e6e5e0;border-radius:6px;box-shadow:0 2px 8px rgba(43,43,41,0.15);",
                     "padding:8px 10px;font-size:12px;line-height:1.4;color:#2b2b29;", horiz, vert),
      tags$div(style = "font-weight:700;font-size:13px;", r$name),
      tags$div(style = "color:#5f5e57;", paste0(input$level, " - ", input$method, " - ", input$year)),
      if (area %in% small_areas())
        tags$div(style = "color:#5f5e57;font-style:italic;", "Below threshold: forecast unreliable"),
      tags$div(style = "margin-top:4px;", paste0("Population: ", format(round(r$population), big.mark = ","))),
      tags$div(paste0(if (cum) paste("Growth since", base_year) else "Annual growth", ": ", pct(r[[measure()]], 2))),
      tags$div(style = "margin-top:4px;",
               lapply(seq_along(share), function(i) tags$div(paste0(names(share)[i], " \u2248 ", pct(share[[i]]))))),
      tags$div(style = "margin-top:4px;color:#5f5e57;font-size:11px;",
               "Components are approximate: they exclude the GCCSA calibration, so may not add exactly to growth.")
    )
  })

  area_series <- reactive({
    req(input$area)
    d <- growth[growth$level == input$level & growth$area == input$area, ]
    req(nrow(d) > 0)  # area picker not yet updated after a change of resolution
    d$method <- factor(d$method, METHODS)
    d
  })
  output$lines <- renderPlot({
    d <- area_series()
    p <- area_lines(d, input$method, d$name[1])
    if (input$area %in% small_areas())
      p <- p + ggplot2::labs(subtitle = paste0("Population below ", format(input$min_pop, big.mark = ","),
                                               ": forecast is unreliable")) +
        ggplot2::theme(plot.subtitle = ggplot2::element_text(colour = "#5f5e57"))
    p
  }, bg = "#fcfcfb")
  output$hover_info <- renderUI({
    h <- input$lines_hover
    if (is.null(h)) return(p(class = "text-muted small", "Hover over the chart for values."))
    d <- area_series()
    year <- levels(factor(d$year))[round(h$x)]
    d <- d[d$year %in% year, ]
    if (!nrow(d)) return(NULL)
    d <- d[order(d$method), ]
    tags$div(class = "small", tags$strong(year),
             lapply(seq_len(nrow(d)), function(i) tags$div(
               tags$span(style = paste0("display:inline-block;width:10px;height:10px;border-radius:2px;margin-right:6px;background:",
                                        METHOD_COLOURS[[as.character(d$method[i])]])),
               paste0(d$method[i], ": ", format(round(d$population[i]), big.mark = ","),
                      if (!is.na(d$growth_annual[i])) paste0("  (", pct(d$growth_annual[i]), " on previous year)")))))
  })

  # One row per area: the selected method first, then the others for comparison
  table_data <- reactive({
    d <- selected()
    wide <- reshape(d[c("area", "name", "method", "population", measure())], idvar = c("area", "name"),
                    timevar = "method", direction = "wide")
    out <- data.frame(Area = wide$name, small = wide$area %in% small_areas())
    for (m in c(input$method, setdiff(METHODS, input$method))) {
      out[[paste0(m, ": population")]] <- wide[[paste0("population.", m)]]
      out[[paste0(m, ": ", tolower(input$measure))]] <- wide[[paste0(measure(), ".", m)]]
    }
    out <- out[order(out$small, -out[[4]]), ]
    if (any(out$small)) names(out)[2] <- paste("Below", format(input$min_pop, big.mark = ","))
    else out$small <- NULL
    out
  })
  output$table_header <- renderText(paste0(input$level, ", ", input$year, " (sorted by ", input$method, " growth)"))
  output$table <- renderTable({
    out <- table_data()
    for (j in grep("population$", names(out))) out[[j]] <- format(round(out[[j]]), big.mark = ",")
    flag <- grep("^Below ", names(out))
    if (length(flag)) out[[flag]] <- ifelse(out[[flag]], "Yes", "")
    for (j in setdiff(grep("population$", names(out), invert = TRUE)[-1], flag)) out[[j]] <- pct(out[[j]], 2)  # growth columns
    out
  }, align = "l", striped = TRUE, hover = TRUE, spacing = "s")

  output$download <- downloadHandler(
    filename = function() paste0("population_", gsub("[^A-Za-z0-9-]+", "_", input$level), "_", input$year, ".csv"),
    content = function(file) write.csv(table_data(), file, row.names = FALSE)
  )
}

shinyApp(ui, server)

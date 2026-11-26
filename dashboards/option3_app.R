# =============================================================================
# Population growth dashboard: Demographic model vs housing capacity model
# =============================================================================
#
# Two methods, side by side:
#   Demographic model     the workbook's sheet 3E: natural increase, annual transition matrix (3D) for internal migration,
#              GCCSA calibration to budget, then net overseas migration.
#   Housing capacity model   the workbook's sheet 3K: each year, dwelling completions (approvals lagged to completion, less
#              abandonment) x residents per dwelling are added to last year's population, then every GCCSA is
#              scaled to the budget total population. No natural increase or migration step of its own.
# The map shows one method, or the difference between the two. The hover pop-up shows both methods and
# everything behind the numbers. The model code is in muni_model.R (hybrid) and option3_model.R (Housing capacity model);
# both are reconciled to the workbook at startup.
#
# Run from the project folder, in R:   shiny::runApp(shiny::shinyAppFile("dashboards/option3_app.R"))
# Needs shiny, bslib, ggplot2, sf, readxl. The first map takes about 20 seconds to draw.


# ---- Model ------------------------------------------------------------------

root <- local({
  d <- normalizePath(getwd())
  while (!dir.exists(file.path(d, "model")) && dirname(d) != d) d <- dirname(d)
  d
})
source(file.path(root, "dashboards", "muni_model.R"))
source(file.path(root, "dashboards", "option3_model.R"))

HYB <- "Demographic model"
OPT <- "Housing capacity model"
METHODS <- c(HYB, OPT)
METHOD_COLOURS <- c("Demographic model" = "#2a78d6", "Housing capacity model" = "#e08a1e")
METHOD_NOTES <- c(
  "Demographic model" = "Workbook sheet 3E: natural increase, then internal migration from the annual transition matrix, scaled to the GCCSA budget, then net overseas migration.",
  "Housing capacity model" = "Workbook sheet 3K: dwellings completed in the year x residents per dwelling (trending from the 2021 Census), added to last year's population, then scaled so each GCCSA matches the budget total population. No migration step of its own.")

inputs <- load_inputs()
lgas <- inputs$lga
o3 <- load_option3(inputs)
names(lgas)[names(lgas) == "code"] <- "LGA code (2025)"
names(lgas)[names(lgas) == "name"] <- "LGA name (2025)"
names(lgas)[names(lgas) == "CI"] <- "Cleanaway C&I region"
names(lgas)[names(lgas) == "Health"] <- "Cleanaway Health region"

hybrid_run <- run_model(inputs, "hybrid")
option3_run <- run_option3(inputs, o3)

# Startup checks: both runs equal the workbook
local({
  e <- read_sheet("3E Muni model", 553, 66)
  wb <- sapply(c(22, 33, 44, 55, 66), function(c) as.numeric(e[6:553, c]))
  mine <- sapply(FY_LABELS, function(y) hybrid_run$end[hybrid_run$year == y])
  if (max(abs(wb - mine)) > 1e-4) stop("Demographic model run does not reproduce workbook sheet 3E")
  d3 <- check_option3(option3_run, o3)
  if (d3 > 1e-4) stop("Housing capacity model run does not reproduce workbook sheet 3K")
  message("Demographic model reconciles with 3E (max difference ", signif(max(abs(wb - mine)), 2),
          "); Housing capacity model reconciles with 3K (max difference ", signif(d3, 2), ")")
})

LEVELS <- c("State" = "State", "GCCSA" = "GCCSA", "Cleanaway C&I region" = "Cleanaway C&I region",
            "Cleanaway Health region" = "Cleanaway Health region", "SA4" = "SA4", "LGA" = "LGA code (2025)")
base_year <- BASE_YEAR
proj_years <- FY_LABELS
years <- c(base_year, proj_years)

# Everything behind the numbers, per LGA and year, summed up to each resolution:
#   Demographic model:   nat, int, cal, nom      natural increase, net internal migration, GCCSA calibration, net overseas migration
#   Housing capacity model: dwh, dwt, dwa           dwellings completed (houses, townhouses, apartments)
#             aph, apt, apa           approvals behind those completions (before abandonment)
#             added, adj              added population (completions x residents per dwelling), GCCSA scaling adjustment
# c-prefixed columns are the same summed from the first projected year to this year.
VARS <- c("nat", "int", "cal", "nom", "dwh", "dwt", "dwa", "aph", "apt", "apa", "added", "adj")
run_table <- function(m) {
  r <- if (m == HYB) hybrid_run else option3_run
  v <- function(x) if (is.null(x)) 0 else x
  data.frame(code = r$code, year = r$year, population = r$end,
             nat = v(r$nat), int = v(r$int), cal = v(r$cal), nom = v(r$nom),
             dwh = v(r$dw_h), dwt = v(r$dw_t), dwa = v(r$dw_a), aph = v(r$ap_h), apt = v(r$ap_t), apa = v(r$ap_a),
             added = v(r$added), adj = v(r$adj))
}
n_lga <- lapply(LEVELS, function(key) table(lgas[[key]]))
build_growth <- function() do.call(rbind, lapply(names(LEVELS), function(level) do.call(rbind, lapply(METHODS, function(m) {
  base <- data.frame(code = lgas[["LGA code (2025)"]], year = base_year, population = lgas$open,
                     matrix(0, nrow(lgas), length(VARS), dimnames = list(NULL, VARS)))
  long <- rbind(base, run_table(m))
  long <- long[order(long$code, match(long$year, years)), ]
  for (v in VARS) long[[paste0("c", v)]] <- ave(long[[v]], long$code, FUN = cumsum)
  key <- LEVELS[[level]]
  long$area <- lgas[[key]][match(long$code, lgas[["LGA code (2025)"]])]
  vars <- c("population", VARS, paste0("c", VARS))
  agg <- aggregate(long[vars], by = long[c("area", "year")], FUN = sum)
  agg <- agg[order(agg$area, match(agg$year, years)), ]
  agg$name <- if (level == "LGA") lgas[["LGA name (2025)"]][match(agg$area, lgas[[key]])] else agg$area
  prev <- ave(agg$population, agg$area, FUN = function(p) c(NA, head(p, -1)))
  b <- agg$population[agg$year == base_year][match(agg$area, agg$area[agg$year == base_year])]
  agg$growth_annual <- agg$population / prev - 1
  agg$growth_cumulative <- agg$population / b - 1
  agg$start_annual <- prev
  agg$start_cum <- b
  agg$n_lga <- as.integer(n_lga[[level]][agg$area])
  cbind(level = level, method = m, agg)
}))))
growth <- build_growth()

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
signed <- function(x) ifelse(is.na(x), "", paste0(ifelse(round(x) < 0, "-", "+"), formatC(abs(round(x)), format = "d", big.mark = ",")))
pp <- function(x, digits = 2) ifelse(is.na(x), "", sprintf(paste0("%+.", digits, "f pp"), 100 * x))
num0 <- function(x) ifelse(is.na(x), "", format(round(x), big.mark = ","))
results_xlsx <- basename(model_xlsx)


# ---- Map shapes -------------------------------------------------------------

# LGA shapes keyed by code, projected to Australian Albers (metres) and simplified to ~500 m.
# Each resolution's shapes are merged from them once per session.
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

# Choropleth for one method and year (or the difference between two). `lim` caps the colour scale.
# Areas whose value is NA (greyed out as too small) are drawn grey, outside the scale.
growth_map <- function(tab, level, states, lim, caption = NULL, labels = function(x) pct(x)) {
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
                                  limits = lim, oob = scales::squish, labels = labels, name = NULL,
                                  na.value = "#c3c2b7") +
    ggplot2::coord_sf(xlim = as.numeric(bbox[c("xmin", "xmax")]), ylim = as.numeric(bbox[c("ymin", "ymax")]),
                      datum = NA) +
    ggplot2::labs(caption = caption) +
    ggplot2::theme_void(base_size = 13) +
    ggplot2::theme(legend.position = "right", legend.key.height = ggplot2::unit(1.6, "cm"),
                   plot.caption = ggplot2::element_text(colour = "#5f5e57", hjust = 0),
                   plot.background = ggplot2::element_rect(fill = "#fcfcfb", colour = NA))
}

# Population of one area over time, one line per method; the selected method is drawn thicker and on top.
area_lines <- function(d, selected, area_name) {
  d <- d[order(d$method == selected), ]
  d$draw_order <- factor(d$method, c(setdiff(METHODS, selected), selected))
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
    ggplot2::scale_colour_manual(values = METHOD_COLOURS, name = NULL) +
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
  title = "Population growth: Demographic model vs housing capacity model",
  theme = bslib::bs_theme(bg = "#fcfcfb", fg = "#2b2b29", primary = "#2a78d6"),
  sidebar = bslib::sidebar(
    width = 300,
    selectInput("level", "Geographic aggregation", names(LEVELS), selected = "SA4"),
    radioButtons("method", "Forecasting method", METHODS),
    selectInput("compare", "Compare with (map shows the difference)", c("None", METHODS)),
    uiOutput("method_note"),
    selectInput("year", "Year", proj_years, selected = tail(proj_years, 1)),
    radioButtons("measure", "Map shows", names(MEASURES)),
    selectInput("states", "Zoom to state(s)", sort(unique(lgas$State)), multiple = TRUE),
    checkboxInput("grey_small", "Grey out small areas", FALSE),
    conditionalPanel("input.grey_small",
      numericInput("min_pop", paste0("Population below (", base_year, ")"), value = 5000, min = 0, step = 1000)),
    selectInput("area", "Area for the chart", NULL),
    downloadButton("download", "Download table (CSV)"),
    p(class = "text-muted small mt-2", paste0("Source: ", results_xlsx, ", sheets 3E (Demographic model) and 3K (Housing capacity model). Base year ", base_year,
                                              "; projections start at ", proj_years[1], "."))
  ),
  tags$head(tags$style(".map-card, .map-card .card-body { overflow: visible !important; }")),
  bslib::layout_columns(
    col_widths = c(7, 5), fill = FALSE,
    bslib::card(class = "map-card", full_screen = TRUE, fill = FALSE, bslib::card_header(textOutput("map_header")),
                div(style = "position: relative;",
                    plotOutput("map", height = "640px",
                               hover = hoverOpts("map_hover", delay = 100, delayType = "debounce", nullOutside = TRUE),
                               click = clickOpts("map_click")),
                    uiOutput("map_popup")),
                p(class = "text-muted small mb-0", "Hover for the detail behind each number. Click an area to chart it on the right.")),
    bslib::card(full_screen = TRUE, bslib::card_header("Population by method"),
                plotOutput("lines", height = "460px", hover = hoverOpts("lines_hover", nullOutside = TRUE)),
                uiOutput("hover_info"))
  ),
  bslib::card(full_screen = TRUE,
              bslib::card_header(textOutput("table_header")),
              div(style = "max-height: 480px; overflow: auto;", tableOutput("table")))
)

server <- function(input, output, session) {
  output$method_note <- renderUI(p(class = "text-muted small", METHOD_NOTES[[input$method]]))
  measure <- reactive(MEASURES[[input$measure]])

  # Areas greyed out: base-year population below the chosen threshold
  small_areas <- reactive({
    if (!isTRUE(input$grey_small) || is.na(input$min_pop)) return(character(0))
    b <- growth[growth$level == input$level & growth$method == HYB & growth$year == base_year, ]
    b$area[b$population < input$min_pop]
  })
  small_note <- reactive(if (length(small_areas()))
    paste0("Grey: population below ", format(input$min_pop, big.mark = ","), " in ", base_year,
           " (", length(small_areas()), " areas)") else NULL)

  # Second method for the difference map; nothing if "None" or the same as the first method
  cmp <- reactive(if (!is.null(input$compare) && input$compare %in% METHODS && input$compare != input$method)
    input$compare else NULL)

  # Direction of every "Difference" (pop-up, table, map): the first method minus the second. With a
  # comparison chosen it follows the map (selected method minus compared method); otherwise Housing capacity model minus Demographic model.
  dir <- reactive(if (!is.null(cmp())) c(input$method, cmp()) else c(OPT, HYB))

  # Rows for the chosen resolution and year, both methods, within the state filter
  selected <- reactive({
    d <- growth[growth$level == input$level & growth$year == input$year, ]
    d[d$area %in% areas_in(input$level, input$states), ]
  })

  # Area picker follows the resolution and state filter; keeps the current area if it's still there
  observe({
    d <- growth[growth$level == input$level & growth$method == HYB & growth$year == base_year, ]
    d <- d[d$area %in% areas_in(input$level, input$states), ]
    d <- d[order(-d$population), ]
    choices <- setNames(d$area, d$name)
    keep <- isolate(input$area)
    updateSelectInput(session, "area", choices = choices,
                      selected = if (!is.null(keep) && keep %in% choices) keep else choices[1])
  })

  output$map_header <- renderText(if (is.null(cmp()))
    paste0(input$measure, ", ", input$year, " - ", input$method, ", by ", input$level) else
    paste0(input$measure, ", ", input$year, ": ", input$method, " minus ", cmp(), ", by ", input$level))
  output$map <- renderPlot({
    d <- selected()
    d$value <- d[[measure()]]
    if (is.null(cmp())) {
      d$value[d$area %in% small_areas()] <- NA  # greyed out, and left out of the colour scale
      # Capped at the 98th percentile so a few tiny LGAs with extreme growth don't wash out the rest
      lim <- quantile(abs(d$value), 0.98, na.rm = TRUE, names = FALSE) * c(-1, 1)
      return(growth_map(d[d$method == input$method, ], input$level, input$states, lim, small_note()))
    }
    # Difference map: first method minus second, in percentage points of growth. Blue = first is higher.
    a <- d[d$method == input$method, c("area", "value")]
    b <- d[d$method == cmp(), c("area", "value")]
    a$value <- a$value - b$value[match(a$area, b$area)]
    a$value[a$area %in% small_areas()] <- NA
    lim <- quantile(abs(a$value), 0.98, na.rm = TRUE, names = FALSE) * c(-1, 1)
    if (!is.finite(lim[2]) || lim[2] == 0) lim <- c(-1e-4, 1e-4)
    cap <- paste0("Blue: ", input$method, " higher than ", cmp(), ". Red: lower.",
                  if (!is.null(small_note())) paste0("  ", small_note()))
    growth_map(a, input$level, input$states, lim, cap, labels = function(x) pp(x, 1))
  }, bg = "#fcfcfb")

  # Area under the mouse. Hover coordinates are in EPSG:3577 metres (the map's CRS), so the area is
  # found by intersecting the point with the drawn geometry.
  area_at <- function(h) {
    if (is.null(h) || is.null(h$x) || is.null(h$y)) return(NULL)
    g <- area_geometry(input$level)
    if (length(input$states)) g <- g[g$area %in% areas_in(input$level, input$states), ]
    pt <- sf::st_sfc(sf::st_point(c(h$x, h$y)), crs = 3577)
    hit <- which(lengths(sf::st_intersects(g, pt)) > 0)
    if (length(hit)) g$area[hit[1]] else NULL
  }

  # Clicking an area on the map points the chart at it (the "Area for the chart" picker follows)
  observeEvent(input$map_click, {
    area <- area_at(input$map_click)
    req(area)
    updateSelectInput(session, "area", selected = area)
  })

  # ---- Pop-up -------------------------------------------------------------
  # One row of the pop-up table: label, then a cell per column; `bold` makes it stand out
  cell <- function(x, ...) tags$td(style = "text-align:right;padding:1px 0 1px 10px;white-space:nowrap;", x, ...)
  prow <- function(label, ..., bold = FALSE, muted = FALSE)
    tags$tr(style = paste0(if (bold) "font-weight:700;" else "", if (muted) "color:#5f5e57;" else ""),
            tags$td(style = "padding:1px 0;", label), lapply(list(...), cell))
  phead <- function(title, ...) tags$tr(tags$th(style = "padding:5px 0 1px;font-size:10px;color:#5f5e57;text-transform:uppercase;letter-spacing:.03em;", title),
                                         lapply(list(...), function(x) tags$th(style = "text-align:right;padding:5px 0 1px 10px;font-size:10px;color:#5f5e57;", x)))

  output$map_popup <- renderUI({
    h <- input$map_hover
    area <- area_at(h)
    if (is.null(area)) return(NULL)
    yr <- input$year
    n_yr <- match(yr, proj_years)
    get <- function(m) growth[growth$level == input$level & growth$method == m & growth$area == area & growth$year == yr, ]
    H <- get(HYB); O <- get(OPT)
    if (nrow(H) != 1 || nrow(O) != 1) return(NULL)  # area not found at this level yet (e.g. just after a level change)

    # Rank by the map's measure among the areas shown, and share of national growth in the year
    rank_in <- function(m) {
      d <- selected(); d <- d[d$method == m, ]
      c(rank(-d[[measure()]], ties.method = "min")[match(area, d$area)], nrow(d))
    }
    nat_growth <- function(m) { d <- growth[growth$level == input$level & growth$method == m & growth$year == yr, ]; sum(d$population - d$start_annual) }
    rk <- list(H = rank_in(HYB), O = rank_in(OPT))
    cagr <- function(r) (r$population / r$start_cum)^(1 / n_yr) - 1
    chg <- function(r) r$population - r$start_annual
    share <- function(r, m) chg(r) / nat_growth(m)

    # Context: where the area sits
    info <- if (input$level == "LGA") {
      l <- lgas[lgas[["LGA code (2025)"]] == area, ]
      paste(l$State, l$GCCSA, l$SA4, sep = " | ")
    } else paste0(H$n_lga, if (H$n_lga == 1) " LGA" else " LGAs")

    # Housing capacity model detail for a single LGA: scale factor and the approvals year each type is built on
    one <- if (input$level == "LGA") option3_run[option3_run$code == area & option3_run$year == yr, ] else NULL
    ay <- function(y) paste0(y - 1, "-", substr(y, 3, 4))

    dd <- dir()
    rA <- if (dd[1] == HYB) H else O; rB <- if (dd[1] == HYB) O else H     # first and second method of the difference
    short <- function(m) if (m == HYB) "demographic model" else "housing capacity model"
    both <- tags$table(style = "width:100%;border-collapse:collapse;",
      phead("Population", "Demographic", "Housing capacity", "Difference"),
      prow("Start of year", num0(H$start_annual), num0(O$start_annual), signed(rA$start_annual - rB$start_annual)),
      prow("End of year", num0(H$population), num0(O$population), signed(rA$population - rB$population), bold = TRUE),
      prow("Change in year", signed(chg(H)), signed(chg(O)), signed(chg(rA) - chg(rB))),
      prow("Growth in year", pct(H$growth_annual, 2), pct(O$growth_annual, 2), pp(rA$growth_annual - rB$growth_annual), bold = measure() == "growth_annual"),
      prow(paste("Growth since", base_year), pct(H$growth_cumulative, 2), pct(O$growth_cumulative, 2), pp(rA$growth_cumulative - rB$growth_cumulative), bold = measure() == "growth_cumulative"),
      prow("Average annual growth", pct(cagr(H), 2), pct(cagr(O), 2), pp(cagr(rA) - cagr(rB))),
      prow(paste0("Base population (", base_year, ")"), num0(H$start_cum), num0(O$start_cum), ""),
      prow("Rank by growth", paste0(rk$H[1], " of ", rk$H[2]), paste0(rk$O[1], " of ", rk$O[2]), "", muted = TRUE),
      prow("Share of national growth", sprintf("%.2f%%", 100 * share(H, HYB)), sprintf("%.2f%%", 100 * share(O, OPT)), "", muted = TRUE))

    st <- function(r, x) pct(x / r$start_annual, 2)   # in-year amount as a share of the year's start population
    hyb <- tags$table(style = "width:100%;border-collapse:collapse;",
      phead("Demographic model: what moved the population", "In year", "% of start", paste("Since", base_year)),
      prow("Natural increase", signed(H$nat), st(H, H$nat), signed(H$cnat)),
      prow("Net internal migration", signed(H$int), st(H, H$int), signed(H$cint)),
      prow("Net overseas migration", signed(H$nom), st(H, H$nom), signed(H$cnom)),
      prow("GCCSA calibration to budget", signed(H$cal), st(H, H$cal), signed(H$ccal)),
      prow("Total change", signed(H$nat + H$int + H$nom + H$cal), st(H, H$nat + H$int + H$nom + H$cal),
           signed(H$cnat + H$cint + H$cnom + H$ccal), bold = TRUE))

    dw <- function(r) r$dwh + r$dwt + r$dwa
    cdw <- function(r) r$cdwh + r$cdwt + r$cdwa
    opt <- tags$table(style = "width:100%;border-collapse:collapse;",
      phead("Housing capacity model: what built the population", "In year", "% of start", paste("Since", base_year)),
      prow("Houses completed", num0(O$dwh), "", num0(O$cdwh)),
      prow("Townhouses completed", num0(O$dwt), "", num0(O$cdwt)),
      prow("Apartments completed", num0(O$dwa), "", num0(O$cdwa)),
      prow("All dwellings completed", num0(dw(O)), "", num0(cdw(O)), bold = TRUE),
      prow("Added population", signed(O$added), st(O, O$added), signed(O$cadded)),
      prow("GCCSA scaling adjustment", signed(O$adj), st(O, O$adj), signed(O$cadj)),
      prow("Total change", signed(O$added + O$adj), st(O, O$added + O$adj), signed(O$cadded + O$cadj), bold = TRUE),
      prow("Residents per new dwelling", if (dw(O) > 0) sprintf("%.2f", O$added / dw(O)) else "", "", if (cdw(O) > 0) sprintf("%.2f", O$cadded / cdw(O)) else "", muted = TRUE),
      prow("Dwellings completed per 1,000 residents", sprintf("%.1f", 1000 * dw(O) / O$start_annual), "", "", muted = TRUE),
      prow("Approvals behind completions (H / T / A)", paste0(num0(O$aph), " / ", num0(O$apt), " / ", num0(O$apa)), "", "", muted = TRUE),
      if (!is.null(one) && nrow(one) == 1) prow("Approvals financial year (H / T / A)", paste(ay(one$ay_h), ay(one$ay_t), ay(one$ay_a), sep = " / "), "", "", muted = TRUE),
      if (!is.null(one) && nrow(one) == 1) prow("Residents per dwelling (H / T / A)", sprintf("%.2f / %.2f / %.2f", one$rp_h, one$rp_t, one$rp_a), "", "", muted = TRUE),
      if (!is.null(one) && nrow(one) == 1) prow("GCCSA scale factor", sprintf("%.4f", one$factor), "", "", muted = TRUE))

    # Place the box 12 px from the cursor, flipped to the other side near the right edge and kept inside the map vertically
    cx <- h$coords_css$x; cy <- h$coords_css$y
    w <- session$clientData$output_map_width; ht <- session$clientData$output_map_height
    box_w <- 440; box_h <- 625
    horiz <- if (!is.null(w) && cx + 12 + box_w > w) paste0("right:", round(w - cx + 12), "px;") else paste0("left:", round(cx + 12), "px;")
    top <- if (!is.null(ht)) max(0, min(cy + 12, ht - box_h)) else cy + 12
    vert <- paste0("top:", round(top), "px;")

    tags$div(
      style = paste0("position:absolute;z-index:1000;pointer-events:none;width:", box_w, "px;background:#fff;",
                     "border:1px solid #e6e5e0;border-radius:6px;box-shadow:0 2px 8px rgba(43,43,41,0.15);",
                     "padding:8px 10px;font-size:11px;line-height:1.25;color:#2b2b29;", horiz, vert),
      tags$div(style = "font-weight:700;font-size:13px;", H$name),
      tags$div(style = "color:#5f5e57;", paste0(input$level, " - ", yr, " - difference = ", short(dd[1]), " minus ", short(dd[2]))),
      tags$div(style = "color:#5f5e57;", info),
      if (area %in% small_areas())
        tags$div(style = "color:#5f5e57;font-style:italic;", "Below threshold: forecast unreliable"),
      both, hyb, opt,
      tags$div(style = "margin-top:6px;color:#5f5e57;font-size:11px;",
               "The housing capacity model has no migration of its own: completions x residents per dwelling (trending), scaled to the GCCSA budget total.")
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

  # One row per area: both methods, their components, and the difference. Same columns in the CSV.
  table_data <- reactive({
    d <- selected()
    cum <- measure() == "growth_cumulative"
    pre <- if (cum) "c" else ""
    H <- d[d$method == HYB, ]; O <- d[d$method == OPT, ]
    O <- O[match(H$area, O$area), ]
    out <- data.frame(Area = H$name, small = H$area %in% small_areas(),
                      `Base population` = H$start_cum, check.names = FALSE)
    gm <- tolower(input$measure)
    out[["Demographic model: population"]] <- H$population
    out[[paste0("Demographic model: ", gm)]] <- H[[measure()]]
    out[["Housing capacity model: population"]] <- O$population
    out[[paste0("Housing capacity model: ", gm)]] <- O[[measure()]]
    A <- if (dir()[1] == HYB) H else O; B <- if (dir()[1] == HYB) O else H
    out[["Difference: population"]] <- A$population - B$population
    out[["Difference: growth"]] <- A[[measure()]] - B[[measure()]]
    sfx <- if (cum) paste("since", base_year) else "in year"
    out[[paste("Demographic model natural increase", sfx)]] <- H[[paste0(pre, "nat")]]
    out[[paste("Demographic model net internal migration", sfx)]] <- H[[paste0(pre, "int")]]
    out[[paste("Demographic model net overseas migration", sfx)]] <- H[[paste0(pre, "nom")]]
    out[[paste("Demographic model GCCSA calibration", sfx)]] <- H[[paste0(pre, "cal")]]
    out[[paste("Housing capacity model houses completed", sfx)]] <- O[[paste0(pre, "dwh")]]
    out[[paste("Housing capacity model townhouses completed", sfx)]] <- O[[paste0(pre, "dwt")]]
    out[[paste("Housing capacity model apartments completed", sfx)]] <- O[[paste0(pre, "dwa")]]
    out[[paste("Housing capacity model added population", sfx)]] <- O[[paste0(pre, "added")]]
    out[[paste("Housing capacity model GCCSA scaling adjustment", sfx)]] <- O[[paste0(pre, "adj")]]
    if (input$level == "LGA") {
      f <- option3_run[option3_run$year == input$year, ]
      out[["Housing capacity model GCCSA scale factor"]] <- f$factor[match(H$area, f$code)]
    }
    out <- if (is.null(cmp())) out[order(out$small, -out[[if (input$method == HYB) "Demographic model: population" else "Housing capacity model: population"]]), ] else
      out[order(out$small, -abs(out[["Difference: growth"]])), ]
    if (any(out$small)) names(out)[2] <- paste("Below", format(input$min_pop, big.mark = ","))
    else out$small <- NULL
    out
  })
  output$table_header <- renderText(paste0(input$level, ", ", input$year, ": difference = ", tolower(dir()[1]), " minus ",
    tolower(dir()[2]), if (is.null(cmp())) paste0(" (sorted by ", input$method, " population)") else " (biggest growth difference first)"))
  output$table <- renderTable({
    out <- table_data()
    flag <- grep("^Below ", names(out))
    if (length(flag)) out[[flag]] <- ifelse(out[[flag]], "Yes", "")
    is_growth <- grepl(": (annual growth|growth since)", names(out))
    for (j in seq_along(out)) {
      nm <- names(out)[j]
      if (j %in% flag || j == 1) next
      out[[j]] <- if (nm == "Difference: growth") pp(out[[j]])
        else if (nm == "Difference: population") signed(out[[j]])
        else if (is_growth[j]) pct(out[[j]], 2)
        else if (grepl("scale factor", nm)) sprintf("%.4f", out[[j]])
        else if (grepl("natural increase|migration|calibration|added|adjustment", nm)) signed(out[[j]])
        else num0(out[[j]])
    }
    out
  }, align = "l", striped = TRUE, hover = TRUE, spacing = "s")

  output$download <- downloadHandler(
    filename = function() paste0("population_", gsub("[^A-Za-z0-9-]+", "_", input$level), "_", input$year, ".csv"),
    content = function(file) write.csv(table_data(), file, row.names = FALSE)
  )
}

shinyApp(ui, server)

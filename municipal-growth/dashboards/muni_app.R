# =============================================================================
# Population growth dashboard: Muni + Dwelling model
# =============================================================================
#
# Two ways of estimating internal migration, everything else identical:
#   Hybrid           the workbook's sheet 3E: annual transition matrix (3D) applied to each
#                    LGA's start population.
#   Dwelling gravity same departures, but arrival targets blend the hybrid's arrivals with arrivals
#                    allocated purely by new dwelling capacity (3J, all types, residents):
#                    target = (1 - gamma) x hybrid arrivals + gamma x capacity-based arrivals.
#                    The transition flows are RAS/IPF-balanced so each origin keeps its departures.
#                    gamma = 0 is the hybrid; gamma = 1 is 100% indicator-driven. Variants: fixed
#                    2025-26 uplift, rolling (each year's uplift), and rolling with gamma fitted on a
#                    2021-22 to 2024-25 backtest.
# Natural increase (linear trend), net overseas migration and the GCCSA budget calibration
# are the same in both. The model itself is in muni_model.R (the hybrid run reproduces the
# workbook's 3E end populations at startup).
#
# Run from the project folder, in R:   shiny::runApp(shiny::shinyAppFile("dashboards/muni_app.R"))
# Needs shiny, bslib, ggplot2, sf, readxl. The first map takes about 20 seconds to draw.


# ---- Model ------------------------------------------------------------------

source(file.path(local({
  d <- normalizePath(getwd())
  while (!dir.exists(file.path(d, "model")) && dirname(d) != d) d <- dirname(d)
  d
}), "dashboards", "muni_model.R"))

# Methods. "Gravity: fixed" and "Gravity: rolling" use the gamma typed in the sidebar (blank = 1);
# "Gravity: fitted" is the rolling variant with gamma fitted on the 2021-22 to 2024-25 backtest.
METHODS <- c("Hybrid", #"Gravity: fixed indicator", "Gravity: rolling indicator", 
             "Gravity: fitted gamma",
             "Gravity: approvals (simple)",
             "Gravity: 2025-26 approvals, 20k+")
# Methods that take the sidebar gamma (none while the fixed and rolling methods are commented out of METHODS)
GAMMA_METHODS <- intersect(c("Gravity: fixed indicator", "Gravity: rolling indicator"), METHODS)
ALL_COLOURS <- c("Hybrid" = "#2a78d6", "Gravity: fixed indicator" = "#e08a1e", "Gravity: rolling indicator" = "#8e5bd0",
                 "Gravity: fitted gamma" = "#1baf7a", "Gravity: approvals (simple)" = "#c43c3b",
                 "Gravity: 2025-26 approvals, 20k+" = "#7a5c2e")
METHOD_COLOURS <- ALL_COLOURS[METHODS]
METHOD_NOTES <- c(
  "Hybrid" = "Workbook sheet 3E: annual transition matrix applied to each LGA's start population.",
  "Gravity: fixed indicator" = "Arrivals = (1 - gamma) x hybrid + gamma x allocated by 2025-26 dwelling capacity uplift, the same every year.",
  "Gravity: rolling indicator" = "Arrivals = (1 - gamma) x hybrid + gamma x allocated by that year's capacity uplift, updated every year.",
  "Gravity: fitted gamma" = "Rolling uplift with gamma fitted on 2021-22 to 2024-25 actual internal migration.",
  "Gravity: approvals (simple)" = "No pipeline: indicator is the year's dwelling approvals x residents per dwelling. Gamma fitted on the same backtest.",
  "Gravity: 2025-26 approvals, 20k+" = "Fixed indicator: 2025-26 approvals x residents per dwelling in every year, no trend. Only LGAs of 20,000+ are re-allocated; smaller LGAs keep hybrid arrivals. Gamma fitted on 20k+ LGAs, 2022-23 to 2024-25.")

inputs <- load_inputs()
lgas <- inputs$lga
hist <- load_history(lgas)
fit <- fit_gamma(inputs, hist)
message("Backtest: fitted gamma ", round(fit$gamma, 3), " (RMSE ", round(fit$rmse), " persons vs ",
        round(fit$grid$rmse[1]), " for the hybrid); approvals indicator gamma ", round(fit$simple$gamma, 3),
        " (RMSE ", round(fit$simple$rmse), "); fixed 20k+ gamma ", round(fit$fixed20$gamma, 3),
        " (RMSE ", round(fit$fixed20$rmse), " vs ", round(fit$fixed20$rmse_hybrid), " hybrid)")
names(lgas)[names(lgas) == "code"] <- "LGA code (2025)"
names(lgas)[names(lgas) == "name"] <- "LGA name (2025)"
names(lgas)[names(lgas) == "CI"] <- "Cleanaway C&I region"
names(lgas)[names(lgas) == "Health"] <- "Cleanaway Health region"

run_method <- function(m, gamma = 1) switch(m,
  "Hybrid" = run_model(inputs, "hybrid"),
  "Gravity: fixed indicator" = run_model(inputs, "fixed", gamma),
  "Gravity: rolling indicator" = run_model(inputs, "rolling", gamma),
  "Gravity: fitted gamma" = run_model(inputs, "rolling", fit$gamma),
  "Gravity: approvals (simple)" = run_model(inputs, "simple", fit$simple$gamma),
  "Gravity: 2025-26 approvals, 20k+" = run_model(inputs, "approvals_fixed", fit$fixed20$gamma, min_pop = 20000))
STATIC_METHODS <- setdiff(METHODS, c("Gravity: fixed indicator", "Gravity: rolling indicator"))
static_runs <- setNames(lapply(STATIC_METHODS, run_method), STATIC_METHODS)

# Startup check: the hybrid run equals the workbook's 3E end populations
local({
  e <- read_sheet("3E Muni model", 553, 66)
  wb <- sapply(c(22, 33, 44, 55, 66), function(c) as.numeric(e[6:553, c]))
  mine <- sapply(FY_LABELS, function(y) static_runs$Hybrid$end[static_runs$Hybrid$year == y])
  if (max(abs(wb - mine)) > 1e-4) stop("Hybrid run does not reproduce workbook sheet 3E")
  message("Hybrid run reconciles with sheet 3E (max difference ", signif(max(abs(wb - mine)), 2), ")")
})

LEVELS <- c("State" = "State", "GCCSA" = "GCCSA", "Cleanaway C&I region" = "Cleanaway C&I region",
            "Cleanaway Health region" = "Cleanaway Health region", "SA4" = "SA4", "LGA" = "LGA code (2025)")
base_year <- BASE_YEAR
proj_years <- FY_LABELS
years <- c(base_year, proj_years)
shown_years <- proj_years

# Population, growth and components for every method, resolution, area and year, stacked.
#   growth_annual     = population / previous year's population - 1
#   growth_cumulative = population / base-year population - 1
#   nat, int, nom     = natural increase, net internal and net overseas migration (persons) in the year
#   cnat, cint, cnom  = the same, summed from the first projected year to this year
#   start_annual, start_cum = population at the start of the year / of the period (base year)
# Areas above LGA level are summed first, then growth is calculated.
build_growth <- function(runs) do.call(rbind, lapply(names(LEVELS), function(level) do.call(rbind, lapply(names(runs), function(m) {
  r <- runs[[m]]
  base <- data.frame(code = lgas[["LGA code (2025)"]], year = base_year, population = lgas$open,
                     nat = 0, int = 0, nom = 0)
  proj <- data.frame(code = r$code, year = r$year, population = r$end, nat = r$nat, int = r$int, nom = r$nom)
  long <- rbind(base, proj)
  long <- long[order(long$code, match(long$year, years)), ]
  for (v in c("nat", "int", "nom")) long[[paste0("c", v)]] <- ave(long[[v]], long$code, FUN = cumsum)
  key <- LEVELS[[level]]
  long$area <- lgas[[key]][match(long$code, lgas[["LGA code (2025)"]])]
  vars <- c("population", "nat", "int", "nom", "cnat", "cint", "cnom")
  agg <- aggregate(long[vars], by = long[c("area", "year")], FUN = sum)
  agg <- agg[order(agg$area, match(agg$year, years)), ]
  agg$name <- if (level == "LGA") lgas[["LGA name (2025)"]][match(agg$area, lgas[[key]])] else agg$area
  prev <- ave(agg$population, agg$area, FUN = function(p) c(NA, head(p, -1)))
  b <- agg$population[agg$year == base_year][match(agg$area, agg$area[agg$year == base_year])]
  agg$growth_annual <- agg$population / prev - 1
  agg$growth_cumulative <- agg$population / b - 1
  agg$start_annual <- prev
  agg$start_cum <- b
  cbind(level = level, method = m, agg)
}))))
static_growth <- build_growth(static_runs)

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
results_xlsx <- basename(model_xlsx)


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
  title = "Population growth: Muni + Dwelling model",
  theme = bslib::bs_theme(bg = "#fcfcfb", fg = "#2b2b29", primary = "#2a78d6"),
  sidebar = bslib::sidebar(
    width = 300,
    selectInput("level", "Geographic aggregation", names(LEVELS), selected = "SA4"),
    radioButtons("method", "Forecasting method", METHODS),
    selectInput("compare", "Compare with (map shows the difference)", c("None", METHODS)),
    conditionalPanel(paste0("['Gravity: fixed indicator', 'Gravity: rolling indicator'].includes(input.method) || ",
                            "['Gravity: fixed indicator', 'Gravity: rolling indicator'].includes(input.compare)"),
      numericInput("gamma", "Gamma: weight on dwelling capacity, 0 to 1 (blank = 1, fully indicator-driven; 0 = hybrid)", value = NA, min = 0, max = 1, step = 0.05)),
    uiOutput("method_note"),
    selectInput("year", "Year", shown_years, selected = tail(shown_years, 1)),
    radioButtons("measure", "Map shows", names(MEASURES)),
    selectInput("states", "Zoom to state(s)", sort(unique(lgas$State)), multiple = TRUE),
    checkboxInput("grey_small", "Grey out small areas", FALSE),
    conditionalPanel("input.grey_small",
      numericInput("min_pop", paste0("Population below (", base_year, ")"), value = 5000, min = 0, step = 1000)),
    selectInput("area", "Area for the chart", NULL),
    downloadButton("download", "Download table (CSV)"),
    p(class = "text-muted small mt-2", paste0("Source: ", results_xlsx, ". Base year ", base_year, "; projections start at ", proj_years[1],
                                              ". Backtest 2021-22 to 2024-25 (net internal migration, one year ahead): hybrid RMSE ",
                                              format(round(fit$grid$rmse[1]), big.mark = ","), " persons; fitted gamma ",
                                              round(fit$gamma, 3), " RMSE ", format(round(fit$rmse), big.mark = ","),
                                              "; approvals-only indicator: gamma ", round(fit$simple$gamma, 3), " RMSE ", format(round(fit$simple$rmse), big.mark = ","),
                                              "; fixed 2025-26 approvals, 20k+ LGAs, 2022-23 to 2024-25: gamma ", round(fit$fixed20$gamma, 3), " RMSE ",
                                              format(round(fit$fixed20$rmse), big.mark = ","), " vs hybrid ", format(round(fit$fixed20$rmse_hybrid), big.mark = ","),
                                              "; gamma = 1 RMSE ", format(round(fit$grid$rmse[fit$grid$gamma == 1]), big.mark = ","), "."))
  ),
  bslib::layout_columns(
    col_widths = c(7, 5),
    bslib::card(full_screen = TRUE, bslib::card_header(textOutput("map_header")),
                div(style = "position: relative;",
                    plotOutput("map", height = "560px",
                               hover = hoverOpts("map_hover", delay = 100, delayType = "debounce", nullOutside = TRUE),
                               click = clickOpts("map_click")),
                    uiOutput("map_popup")),
                p(class = "text-muted small mb-0", "Click an area on the map to chart it on the right.")),
    bslib::card(full_screen = TRUE, bslib::card_header("Population by method"),
                plotOutput("lines", height = "460px", hover = hoverOpts("lines_hover", nullOutside = TRUE)),
                uiOutput("hover_info"))
  ),
  bslib::card(full_screen = TRUE,
              bslib::card_header(textOutput("table_header")),
              div(style = "max-height: 480px; overflow: auto;", tableOutput("table")))
)

server <- function(input, output, session) {
  # Gamma for the two user-set gravity methods: blank means 1
  gamma <- debounce(reactive(if (is.null(input$gamma) || is.na(input$gamma) || input$gamma < 0) 1 else min(input$gamma, 1)), 600)
  growth_r <- reactive({
    if (!length(GAMMA_METHODS)) return(static_growth)
    b <- gamma()
    runs <- setNames(lapply(GAMMA_METHODS, run_method, gamma = b), GAMMA_METHODS)
    g <- rbind(static_growth, build_growth(runs))
    g[order(match(g$method, METHODS)), ]
  })
  # `growth` is read lazily inside reactives below, so it always reflects the current gamma
  makeActiveBinding("growth", function() growth_r(), environment())

  output$method_note <- renderUI({
    b <- if (input$method %in% GAMMA_METHODS) paste0(" Gamma = ", format(gamma()), ".") else
      if (input$method == "Gravity: fitted gamma") paste0(" Fitted gamma = ", format(round(fit$gamma, 3)), ".") else
      if (input$method == "Gravity: approvals (simple)") paste0(" Fitted gamma = ", format(round(fit$simple$gamma, 3)), ".") else
      if (input$method == "Gravity: 2025-26 approvals, 20k+") paste0(" Fitted gamma = ", format(round(fit$fixed20$gamma, 3)), ".") else ""
    p(class = "text-muted small", METHOD_NOTES[[input$method]], b)
  })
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

  # Second method for the difference map; nothing if "None" or the same as the first method
  cmp <- reactive(if (!is.null(input$compare) && input$compare %in% METHODS && input$compare != input$method)
    input$compare else NULL)
  signed <- function(x) paste0(ifelse(x < 0, "-", "+"), formatC(abs(round(x)), format = "d", big.mark = ","))
  pp <- function(x, digits = 2) ifelse(is.na(x), "", sprintf(paste0("%+.", digits, "f pp"), 100 * x))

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

  output$map_header <- renderText(if (is.null(cmp()))
    paste0(input$measure, ", ", input$year, " - ", input$method, ", by ", input$level) else
    paste0(input$measure, ", ", input$year, ": ", input$method, " minus ", cmp(), ", by ", input$level))
  output$map <- renderPlot({
    d <- selected()
    d$value <- d[[measure()]]
    if (is.null(cmp())) {
      d$value[d$area %in% small_areas()] <- NA  # greyed out, and left out of the colour scale
      # Same scale for all methods, capped at the 98th percentile so a few tiny LGAs with
      # extreme growth don't wash out the rest; areas beyond the cap get the end colour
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

  # Pop-up for the area under the mouse. Hover coordinates are in EPSG:3577 metres (the
  # map's CRS), so the area is found by intersecting the point with the drawn geometry.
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

  output$map_popup <- renderUI({
    h <- input$map_hover
    area <- area_at(h)
    if (is.null(area)) return(NULL)
    r <- growth[growth$level == input$level & growth$method == input$method & growth$area == area &
                  growth$year == input$year, ]
    if (nrow(r) != 1) return(NULL)  # area not found at this level yet (e.g. just after a level change)
    r2 <- if (!is.null(cmp())) growth[growth$level == input$level & growth$method == cmp() &
                                        growth$area == area & growth$year == input$year, ] else NULL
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
      if (!is.null(r2) && nrow(r2) == 1) tags$div(style = "margin-top:4px;padding-top:4px;border-top:1px solid #e6e5e0;",
        tags$div(paste0(cmp(), ": ", format(round(r2$population), big.mark = ","), ", ", pct(r2[[measure()]], 2))),
        tags$div(style = "font-weight:700;", paste0("Difference: ", signed(r$population - r2$population),
                                                    " people, ", pp(r[[measure()]] - r2[[measure()]])))),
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
    if (!is.null(cmp())) {
      # Comparison: just the two methods, biggest growth difference first
      A <- input$method; B <- cmp(); gm <- tolower(input$measure)
      out <- out[c("Area", "small", paste0(c(A, B), ": population"), paste0(c(A, B), ": ", gm))]
      out[["Difference: population"]] <- out[[3]] - out[[4]]
      out[["Difference: growth"]] <- out[[5]] - out[[6]]
      out <- out[order(out$small, -abs(out[["Difference: growth"]])), ]
    } else out <- out[order(out$small, -out[[4]]), ]
    if (any(out$small)) names(out)[2] <- paste("Below", format(input$min_pop, big.mark = ","))
    else out$small <- NULL
    out
  })
  output$table_header <- renderText(if (is.null(cmp()))
    paste0(input$level, ", ", input$year, " (sorted by ", input$method, " growth)") else
    paste0(input$level, ", ", input$year, ": ", input$method, " vs ", cmp(), " (biggest growth difference first)"))
  output$table <- renderTable({
    out <- table_data()
    flag <- grep("^Below ", names(out))
    if (length(flag)) out[[flag]] <- ifelse(out[[flag]], "Yes", "")
    dpop <- which(names(out) == "Difference: population"); dgr <- which(names(out) == "Difference: growth")
    if (length(dpop)) out[[dpop]] <- signed(out[[dpop]])
    if (length(dgr)) out[[dgr]] <- pp(out[[dgr]])
    for (j in setdiff(grep("population$", names(out)), dpop)) out[[j]] <- format(round(out[[j]]), big.mark = ",")
    for (j in setdiff(grep("population$", names(out), invert = TRUE)[-1], c(flag, dgr))) out[[j]] <- pct(out[[j]], 2)  # growth columns
    out
  }, align = "l", striped = TRUE, hover = TRUE, spacing = "s")

  output$download <- downloadHandler(
    filename = function() paste0("population_", gsub("[^A-Za-z0-9-]+", "_", input$level), "_", input$year, ".csv"),
    content = function(file) write.csv(table_data(), file, row.names = FALSE)
  )
}

shinyApp(ui, server)

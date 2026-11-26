# =============================================================================
# Population growth dashboard
# =============================================================================
#
# Compares two LGA population forecasts at any resolution (State, GCCSA,
# Cleanaway region, SA4, LGA):
#
#   Annualised 5-year Census Method 2 of the benchmarks workbook ("... v3.xlsx", sheet
#                           '2.5 Results'): internal moves from the annualised 2021 Census
#                           5-year transition matrix
#   Linear growth           the forecast in "20261030 ... Muni Growth Benchmarks v2.csv"
#
# Both start from the same 2024-25 (June 2025) population: each LGA's ABS ERP,
# scaled so every GCCSA adds up to its 2024-25 figure in PROJECTIONS (see
# calibrate_base()). This is the base both workbook methods are built from.
#
# The workbook is read for the values Excel last calculated: after changing it,
# open it in Excel, let it calculate and save, then restart the dashboard.
#
# Run from the project folder, in R:   shiny::runApp(shiny::shinyAppFile("archive/scripts/app.R"))
# (or open this file in RStudio and press "Run App"). Needs shiny, ggplot2, sf, readxl.
# Startup takes a few seconds, plus about 20 seconds for the first map.


# ---- Settings ---------------------------------------------------------------

linear_csv <- "archive/workbooks/20261030 CLEA2026.04 - Muni Growth Benchmarks v2.csv"
method2_xlsx <- "model/20261103 CLEA2026.04 - Muni Growth Benchmarks v3.xlsx"
method2_sheet <- "2.5 Results"

# Method names, in the order shown, with their line colours (fixed per method, so a
# method keeps its colour whichever is selected)
METHODS <- c("Annualised 5-year Census", "Linear growth")
METHOD_COLOURS <- setNames(c("#eb6834", "#1baf7a"), METHODS)


# ---- Forecasts --------------------------------------------------------------

options(popgrowth.skip_run = TRUE)  # load the model's functions without running it
source("archive/scripts/population_growth.R", local = TRUE)  # into this file's environment, so the model's functions see `results` below

# A results sheet of the benchmarks workbook (layout of '1.3 Results' / '2.5 Results'):
# header row 10 with "ERP 2025-26" etc., then one row per LGA with its code in column B.
# Returns the same shape as read_linear(). Uses the values Excel last saved; a workbook
# that hasn't been calculated and saved in Excel has none, which is reported as an error.
read_results_sheet <- function(path, sheet, lgas) {
  hdr <- names(readxl::read_excel(path, sheet = sheet, range = "B10:Q10", .name_repair = "minimal"))
  vals <- as.data.frame(readxl::read_excel(path, sheet = sheet, range = "B11:Q558", col_names = FALSE,
                                           .name_repair = "minimal"))
  erp_cols <- grep("^ERP [0-9]{4}-[0-9]{2}$", hdr)
  if (!length(erp_cols)) stop("No 'ERP <year>' columns in row 10 of '", sheet, "' in ", path)
  pops <- sapply(vals[erp_cols], as.numeric)
  if (all(is.na(pops)))
    stop("'", sheet, "' in ", path, " has no calculated values. Open the workbook in Excel, ",
         "let it finish calculating, save it, then restart the dashboard.")
  colnames(pops) <- paste0("population.", sub("ERP ", "", hdr[erp_cols]))
  row <- match(lgas$code, as.character(vals[[1]]))
  if (anyNA(row)) stop("LGAs missing from '", sheet, "': ", paste(lgas$lga[is.na(row)], collapse = ", "))
  if (anyNA(pops[row, ])) stop("'", sheet, "' has blank or error values for some LGAs; check the workbook")
  data.frame(lgas[c("code", "lga", "state", "gccsa", "sa4", "cleanaway_region")],
             "population.2024-25" = lgas$erp_2025, pops[row, , drop = FALSE],
             check.names = FALSE)
}

# The linear growth forecast: one row per LGA, ERP columns "ERP 2025-26" etc. The
# CSV was saved from Excel with percent formatting on some cells, so "6013113.82%"
# means 60131.1382.
read_linear <- function(path, lgas) {
  csv <- read.csv(path, skip = 9, check.names = FALSE, colClasses = "character",
                  fileEncoding = "UTF-8-BOM")
  csv <- csv[grepl("^[0-9]+$", trimws(csv[["LGA code (2025)"]])), ]  # LGA rows only
  erp_cols <- grep("^ERP [0-9]{4}-[0-9]{2}$", names(csv), value = TRUE)
  to_num <- function(x) {
    x <- gsub(",", "", trimws(x))
    v <- as.numeric(sub("%$", "", x))
    ifelse(grepl("%$", x), v / 100, v)
  }
  pops <- sapply(csv[erp_cols], to_num)
  colnames(pops) <- paste0("population.", sub("ERP ", "", erp_cols))

  # Regions come from the model's LGA table (matched by code), so both methods
  # aggregate identically; the base year is the GCCSA-calibrated June 2025 population
  row <- match(lgas$code, trimws(csv[["LGA code (2025)"]]))
  if (anyNA(row)) stop("LGAs missing from ", path, ": ", paste(lgas$lga[is.na(row)], collapse = ", "))
  data.frame(lgas[c("code", "lga", "state", "gccsa", "sa4", "cleanaway_region")],
             "population.2024-25" = lgas$erp_2025, pops[row, , drop = FALSE],
             check.names = FALSE)
}

# June 2025 population for every LGA, calibrated to PROJECTIONS: each LGA's ABS ERP
# times (its GCCSA's PROJECTIONS 2024-25 population / the GCCSA's total ABS ERP), so every
# GCCSA adds up to PROJECTIONS. LGAs outside every projected GCCSA (Other Territories)
# keep their ERP. Prints each GCCSA's factor.
calibrate_base <- function(lgas, gccsa_proj) {
  base_year <- colnames(gccsa_proj)[1]
  erp <- tapply(lgas$erp_2025, lgas$gccsa, sum)
  factor <- gccsa_proj[, base_year] / erp[rownames(gccsa_proj)]
  message("June 2025 calibration factor by GCCSA (PROJECTIONS ", base_year, " / ABS ERP):")
  print(round(factor, 4))
  f <- factor[lgas$gccsa]
  lgas$erp_2025 * ifelse(is.na(f), 1, f)
}

build_forecasts <- function() {
  raw <- read_raw()

  inputs <- prepare_inputs(raw)
  inputs$lgas$erp_2025 <- calibrate_base(inputs$lgas, inputs$gccsa_projections)

  message("Annualised 5-year Census (", method2_xlsx, ", '", method2_sheet, "') ...")
  five_year <- read_results_sheet(method2_xlsx, method2_sheet, inputs$lgas)

  message("Linear growth ...")
  linear <- read_linear(linear_csv, inputs$lgas)

  projections <- setNames(list(five_year, linear), METHODS)
  # Only the years every method covers
  years <- Reduce(intersect, lapply(projections, projection_years))
  projections <- lapply(projections, function(p) p[c("code", "lga", "state", "gccsa", "sa4",
                                                     "cleanaway_region", paste0("population.", years))])
  list(results = list(inputs = inputs), projections = projections, years = years)
}


forecasts <- build_forecasts()
results <- forecasts$results  # area_geometry() reads the LGA -> region assignment from here

# Population and growth for every method, resolution, area and year, stacked
growth <- do.call(rbind, lapply(LEVELS, function(level) do.call(rbind, lapply(METHODS, function(m)
  cbind(level = level, method = m, population_table(level, forecasts$projections[[m]]))))))
growth$area <- as.character(growth$area)
projected_years <- forecasts$years[-1]


# State(s) each area sits in, for the state filter
area_states <- do.call(rbind, lapply(LEVELS, function(level) {
  lgas <- results$inputs$lgas
  unique(data.frame(level = level, area = as.character(lgas[[level_column(level)]]), state = lgas$state))
}))
areas_in <- function(level, states) {
  a <- area_states[area_states$level == level, ]
  if (length(states)) a <- a[a$state %in% states, ]
  unique(a$area)
}

MEASURES <- c("Annual growth" = "growth_annual", "Growth since 2024-25" = "growth_cumulative")
pct <- function(x, digits = 1) ifelse(is.na(x), "", sprintf(paste0("%+.", digits, "f%%"), 100 * x))


# ---- Charts -----------------------------------------------------------------

# Choropleth of growth for one method and year. `lim` is passed in so that every
# method uses the same colour scale: the same shade means the same growth whichever
# method is shown.
growth_map <- function(tab, level, states, lim, title) {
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
                                  limits = lim, oob = scales::squish, labels = function(x) pct(x),
                                  name = NULL) +
    ggplot2::coord_sf(xlim = as.numeric(bbox[c("xmin", "xmax")]), ylim = as.numeric(bbox[c("ymin", "ymax")]),
                      datum = NA) +
    ggplot2::labs(title = title) +
    ggplot2::theme_void(base_size = 13) +
    ggplot2::theme(legend.position = "right", legend.key.height = ggplot2::unit(1.6, "cm"),
                   plot.title = ggplot2::element_text(colour = "#2b2b29", margin = ggplot2::margin(b = 6)),
                   plot.background = ggplot2::element_rect(fill = "#fcfcfb", colour = NA))
}

# Population of one area over time, one line per method; the selected method is
# drawn thicker. Lines are labelled at their right-hand end as well as in the legend.
area_lines <- function(d, selected, area_name) {
  # Draw the selected method last, so it sits on top where lines coincide
  d <- d[order(d$method == selected), ]
  d$draw_order <- factor(d$method, c(setdiff(METHODS, selected), selected))
  # End labels: methods ending within 0.1% of each other share one label
  last <- d[d$year == max(d$year), ]
  last <- last[order(last$population), ]
  last <- last[c(TRUE, diff(last$population) / head(last$population, -1) > 0.001), ]
  last$label <- format(round(last$population), big.mark = ",")
  # Push labels apart vertically so they don't overprint (at least 5% of the y range)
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
  title = "Population growth forecasts",
  theme = bslib::bs_theme(bg = "#fcfcfb", fg = "#2b2b29", primary = "#2a78d6"),
  sidebar = bslib::sidebar(
    width = 300,
    selectInput("level", "Geographic aggregation", LEVELS, selected = "SA4"),
    radioButtons("method", "Forecasting method", METHODS),
    selectInput("year", "Year", projected_years, selected = tail(projected_years, 1)),
    radioButtons("measure", "Map shows", names(MEASURES)),
    selectInput("states", "Zoom to state(s)", sort(unique(results$inputs$lgas$state)), multiple = TRUE),
    selectInput("area", "Area for the chart", NULL),
    downloadButton("download", "Download table (CSV)"),
    p(class = "text-muted small mt-2",
      "2024-25 is each LGA's ABS ERP scaled so its GCCSA matches PROJECTIONS 2024-25; both methods start from it.")
  ),
  bslib::layout_columns(
    col_widths = c(7, 5),
    bslib::card(full_screen = TRUE, bslib::card_header(textOutput("map_header")),
                plotOutput("map", height = "560px")),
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

  # Rows for the chosen resolution and year, all methods, within the state filter
  selected <- reactive({
    d <- growth[growth$level == input$level & growth$year == input$year, ]
    d[d$area %in% areas_in(input$level, input$states), ]
  })

  # Area picker follows the resolution and state filter; keeps the current area if it's still there
  observe({
    d <- growth[growth$level == input$level & growth$method == METHODS[1] & growth$year == projected_years[1], ]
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
    # Same scale for all methods, capped at the 98th percentile so a few tiny LGAs with
    # extreme growth don't wash out the rest; areas beyond the cap get the end colour
    lim <- quantile(abs(d$value), 0.98, na.rm = TRUE, names = FALSE) * c(-1, 1)
    growth_map(d[d$method == input$method, ], input$level, input$states, lim, NULL)
  }, bg = "#fcfcfb")

  area_series <- reactive({
    req(input$area)
    d <- growth[growth$level == input$level & growth$area == input$area, ]
    req(nrow(d) > 0)  # area picker not yet updated after a change of resolution
    d$method <- factor(d$method, METHODS)
    d
  })
  output$lines <- renderPlot({
    d <- area_series()
    area_lines(d, input$method, d$name[1])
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

  # One row per area: the selected method first, then the other for comparison
  table_data <- reactive({
    d <- selected()
    wide <- reshape(d[c("area", "name", "method", "population", measure())], idvar = c("area", "name"),
                    timevar = "method", direction = "wide")
    others <- setdiff(METHODS, input$method)
    out <- data.frame(Area = wide$name)
    for (m in c(input$method, others)) {
      out[[paste0(m, ": population")]] <- wide[[paste0("population.", m)]]
      out[[paste0(m, ": ", tolower(input$measure))]] <- wide[[paste0(measure(), ".", m)]]
    }
    out[order(-out[[3]]), ]
  })
  output$table_header <- renderText(paste0(input$level, ", ", input$year, " (sorted by ", input$method, " growth)"))
  output$table <- renderTable({
    out <- table_data()
    for (j in grep("population$", names(out))) out[[j]] <- format(round(out[[j]]), big.mark = ",")
    for (j in grep("population$", names(out), invert = TRUE)[-1]) out[[j]] <- pct(out[[j]], 2)  # growth columns (not Area)
    out
  }, align = "l", striped = TRUE, hover = TRUE, spacing = "s")

  output$download <- downloadHandler(
    filename = function() paste0("population_", gsub("[^A-Za-z0-9-]+", "_", input$level), "_", input$year, ".csv"),
    content = function(file) write.csv(table_data(), file, row.names = FALSE)
  )
}

shinyApp(ui, server)

# =============================================================================
# Housing supply vs migration, 2016-21: test dashboard (council / LGA level)
# =============================================================================
#
# Did councils that added more dwellings over 2016-21 also gain more people, and through
# which channel (moves within Australia, overseas arrivals)? Compared within SA4s (local
# labour markets), within GCCSAs, or nationally.
#
# Data: test/housing_test.rds, made by test/prepare_housing_test.R (run that first).
#
# Run from the project folder:
#   shiny::runApp(shiny::shinyAppFile("dashboards/housing_test_app.R"))

# Paths are found from the project folder (the one containing model/), wherever R was started.
project_root <- local({
  d <- normalizePath(getwd())
  while (!dir.exists(file.path(d, "model")) && dirname(d) != d) d <- dirname(d)
  d
})
d <- readRDS(file.path(project_root, "test", "housing_test.rds"))
L <- d$lgas

OUTCOMES <- c("Population growth" = "pop_growth",
              "People moving in from elsewhere in Australia" = "arrivals_rate",
              "People moving out to elsewhere in Australia" = "departures_rate",
              "Net moves within Australia (in minus out)" = "net_internal_rate",
              "People arriving from overseas" = "overseas_rate")
SHORT <- c(pop_growth = "population growth", arrivals_rate = "people moving in", departures_rate = "people moving out",
           net_internal_rate = "net moves within Australia", overseas_rate = "overseas arrivals")
VIEWS <- c("Against other councils in the same SA4 (recommended)" = "sa4",
           "Against other councils in the same capital city or rest of state" = "gccsa",
           "Against all councils nationally" = "all")
VIEW_PHRASE <- c(sa4 = "its SA4's average", gccsa = "its region's average", all = "the national average")
GROUP_COLOURS <- c("Capital city" = "#2a78d6", "Rest of state" = "#eb6834")
INK <- "#2b2b29"; MUTED <- "#5f5e57"; GRID <- "#e6e5e0"; BG <- "#fcfcfb"
pct <- function(x, digits = 1) ifelse(is.na(x), "", sprintf(paste0("%+.", digits, "f%%"), 100 * x))
f0 <- function(x) format(round(x), big.mark = ",", trim = TRUE)

strength <- function(r) {
  if (is.na(r)) return("not enough data")
  a <- abs(r); dir <- if (r >= 0) "" else " (in the opposite direction)"
  paste0(if (a >= 0.7) "a strong link" else if (a >= 0.4) "a moderate link" else if (a >= 0.2) "a weak link" else "little or no link", dir)
}

# Weighted correlation, slope and R-squared (weights = 2016 population)
wstats <- function(x, y, w) {
  ok <- is.finite(x) & is.finite(y) & is.finite(w); x <- x[ok]; y <- y[ok]; w <- w[ok] / sum(w[ok])
  mx <- sum(w * x); my <- sum(w * y)
  sxy <- sum(w * (x - mx) * (y - my)); sxx <- sum(w * (x - mx)^2); syy <- sum(w * (y - my)^2)
  list(r = sxy / sqrt(sxx * syy), slope = sxy / sxx, intercept = my - sxy / sxx * mx, r2 = sxy^2 / (sxx * syy), n = length(x))
}

# Values relative to the population-weighted average of the council's group (SA4 or GCCSA).
# Councils alone in their group have nothing to compare with and are dropped.
relative_to <- function(df, group, cols) {
  if (group == "all") return(df)
  df <- df[ave(rep(1, nrow(df)), df[[group]], FUN = length) > 1, ]; g <- df[[group]]
  for (v in cols) df[[v]] <- df[[v]] - ave(df[[v]] * df$erp2016, g, FUN = sum) / ave(df$erp2016, g, FUN = sum)
  df
}

# Timing: within each council, a year of faster-than-usual growth in homes compared with
# population growth k years before or after (both de-meaned by council; weighted by population).
lead_lag <- function(codes) {
  P <- d$dw_panel[d$dw_panel$code %in% codes, ]; G <- d$pop_panel[d$pop_panel$code %in% codes, ]
  do.call(rbind, lapply(-3:3, function(k) {
    m <- merge(P, transform(G, year = year - k), by = c("code", "year"))
    m <- m[is.finite(m$dw_growth) & is.finite(m$pop_growth), ]
    if (nrow(m) < 30) return(data.frame(k = k, r = NA, n = nrow(m)))
    m$x <- m$dw_growth - ave(m$dw_growth, m$code); m$y <- m$pop_growth - ave(m$pop_growth, m$code)
    data.frame(k = k, r = wstats(m$x, m$y, m$pop)$r, n = nrow(m))
  }))
}

theme_dash <- function() ggplot2::theme_minimal(base_size = 13) +
  ggplot2::theme(panel.grid.minor = ggplot2::element_blank(),
                 panel.grid.major = ggplot2::element_line(colour = GRID, linewidth = 0.3),
                 axis.text = ggplot2::element_text(colour = MUTED), axis.title = ggplot2::element_text(colour = MUTED),
                 plot.title = ggplot2::element_text(colour = INK), plot.subtitle = ggplot2::element_text(colour = MUTED),
                 plot.caption = ggplot2::element_text(colour = MUTED, hjust = 0),
                 legend.position = "top", legend.justification = "left", legend.title = ggplot2::element_blank(),
                 plot.background = ggplot2::element_rect(fill = BG, colour = NA))

library(shiny)

ui <- bslib::page_sidebar(
  title = "Housing supply and migration, 2016 to 2021",
  fillable = FALSE,  # keep each chart at its set height
  theme = bslib::bs_theme(bg = BG, fg = INK, primary = "#2a78d6"),
  sidebar = bslib::sidebar(
    width = 320,
    selectInput("outcome", "What to test against new housing", OUTCOMES, selected = "net_internal_rate"),
    radioButtons("view", "Compare councils", VIEWS),
    p(class = "text-muted small",
      "Comparing within an SA4 (a local labour market) asks the sharpest question: among nearby councils, did the ones that built ",
      "more grow more? The forecasts already fix each region's total, so what matters is how growth is shared within it."),
    checkboxGroupInput("groups", "Show", names(GROUP_COLOURS), selected = names(GROUP_COLOURS)),
    checkboxInput("drop_small", sprintf("Leave out councils under %s people", format(d$small_lga, big.mark = ",")), TRUE),
    checkboxInput("drop_approx", "Leave out councils with approximate home counts", FALSE),
    tags$hr(),
    p(class = "text-muted small", tags$strong("Data. "),
      "Homes: ABS estimated dwelling stock by SA2, June 2016 to June 2021, added up to councils. ",
      "Moves: 2021 Census, where people lived five years earlier. ",
      "Population: ABS estimated resident population. Moves are shown as a share of each council's 2016 population."),
    p(class = "text-muted small", tags$strong("Home counts by council. "),
      "Each SA2 is given to the council holding at least 95% of its land, or split between councils by land area. ",
      "Councils where more than a quarter of homes come from such splits are marked approximate, because land area ",
      "is a rough guide to where homes are.")
  ),
  bslib::card(
    bslib::card_header("What this tests"),
    p("If new housing is a good guide to where people will go, then over 2016 to 2021 two things should hold:"),
    tags$ol(
      tags$li("Councils that built more homes gained more residents, and more people moving in."),
      tags$li("New homes came first and residents followed, rather than the other way round.")),
    p(class = "text-muted small", "Pick a measure on the left. Each chart below says what it shows and how to read it.")),
  bslib::layout_columns(
    col_widths = c(7, 5),
    bslib::card(full_screen = TRUE, bslib::card_header(textOutput("scatter_title")),
                p(class = "text-muted small", textOutput("scatter_howto", inline = TRUE)),
                plotOutput("scatter", height = "470px", hover = hoverOpts("scatter_hover", nullOutside = TRUE)),
                uiOutput("scatter_info")),
    bslib::card(full_screen = TRUE, bslib::card_header("How strong is the link?"),
                uiOutput("stats"),
                tags$strong(class = "small", "The same test for every measure"),
                p(class = "text-muted small", "Correlation from -1 to 1. Above about 0.7 is strong; below about 0.2 is little or no link."),
                plotOutput("all_outcomes", height = "300px"))
  ),
  bslib::layout_columns(
    col_widths = c(6, 6),
    bslib::card(full_screen = TRUE, bslib::card_header("How many residents did each new home add?"),
                p(class = "text-muted small",
                  "Population added divided by homes added, 2016 to 2021. Near the dashed line (residents per home across all ",
                  "housing) means new homes filled like existing ones. Well below it in councils that built a lot suggests new homes ",
                  "sat empty for a while, or replaced older homes. Holiday-home areas sit low throughout. This checks the vacancy concern."),
                plotOutput("absorb", height = "380px", hover = hoverOpts("absorb_hover", nullOutside = TRUE)),
                uiOutput("absorb_info")),
    bslib::card(full_screen = TRUE, bslib::card_header("Which comes first: new homes or new residents?"),
                p(class = "text-muted small",
                  "For each council, years when it built faster than usual are compared with its population growth in the years ",
                  "before and after. Tall bars on the left: population grew first and building followed (housing responding to demand). ",
                  "Tall bars on the right: homes came first and residents followed (housing leading)."),
                uiOutput("timing_verdict"),
                plotOutput("timing", height = "340px"),
                p(class = "text-muted small",
                  "Homes: each year to June, 2017 to 2022. Population: each year to June, 2014 to 2025. Includes the COVID years, when ",
                  "population growth stalled while homes already under construction kept being finished. Population between Censuses ",
                  "is an ABS estimate, so treat this chart as indicative."))
  ),
  bslib::card(full_screen = TRUE,
              bslib::card_header("All councils"),
              p(class = "text-muted small",
                "Growth and moves are over the five years 2016 to 2021, as a share of 2016 population. Sorted by growth in homes."),
              div(style = "max-height: 420px; overflow-y: auto;", tableOutput("table")),
              downloadButton("download", "Download councils (CSV)"))
)

server <- function(input, output, session) {
  base <- reactive({
    req(length(input$groups) > 0)
    df <- L[L$capital %in% input$groups, ]
    if (isTRUE(input$drop_small)) df <- df[!df$small, ]
    if (isTRUE(input$drop_approx)) df <- df[!df$approx, ]
    df
  })
  view_data <- reactive(relative_to(base(), input$view, c("dw_growth", unname(OUTCOMES))))
  outcome_label <- reactive(names(OUTCOMES)[OUTCOMES == input$outcome])
  rel <- reactive(input$view != "all")

  output$scatter_title <- renderText(paste0("Did councils that built more homes see more ", SHORT[[input$outcome]], "?"))
  output$scatter_howto <- renderText(if (rel()) paste0(
    "Each dot is a council, sized by population. Right of centre: it built more homes than ", VIEW_PHRASE[[input$view]], ". ",
    "Above centre: it had more ", SHORT[[input$outcome]], " than ", VIEW_PHRASE[[input$view]], ". ",
    "Dots running from bottom left to top right mean housing and ", SHORT[[input$outcome]], " go together. Dashed line: the trend.")
    else paste0("Each dot is a council, sized by population. Further right: more growth in homes. Higher: more ",
    SHORT[[input$outcome]], ". Dots running from bottom left to top right mean they go together. Dashed line: the trend."))
  output$scatter <- renderPlot({
    df <- view_data(); req(nrow(df) > 2)
    s <- wstats(df$dw_growth, df[[input$outcome]], df$erp2016)
    ggplot2::ggplot(df, ggplot2::aes(dw_growth, .data[[input$outcome]])) +
      ggplot2::geom_hline(yintercept = 0, colour = GRID) + ggplot2::geom_vline(xintercept = 0, colour = GRID) +
      ggplot2::geom_abline(intercept = s$intercept, slope = s$slope, colour = MUTED, linewidth = 0.6, linetype = "dashed") +
      ggplot2::geom_point(ggplot2::aes(size = erp2016, colour = capital), alpha = 0.75) +
      ggplot2::scale_colour_manual(values = GROUP_COLOURS) +
      ggplot2::scale_size_area(max_size = 9, guide = "none") +
      ggplot2::scale_x_continuous(labels = function(x) pct(x, 0)) +
      ggplot2::scale_y_continuous(labels = function(x) pct(x, 0)) +
      ggplot2::labs(x = if (rel()) paste0("Growth in homes, 2016 to 2021, compared with ", VIEW_PHRASE[[input$view]]) else "Growth in homes, 2016 to 2021",
                    y = if (rel()) paste0(outcome_label(), ",\ncompared with ", VIEW_PHRASE[[input$view]]) else outcome_label()) +
      theme_dash()
  }, bg = BG)
  council_info <- function(code) {
    a <- L[L$code == code, ]
    tags$div(class = "small",
      tags$strong(a$lga), sprintf(" (SA4: %s; %s)", a$sa4, a$gccsa),
      if (a$approx) tags$span(class = "text-muted", " - approximate home count"), tags$br(),
      sprintf("Population %s in 2016, %s in 2021 (%s). Homes added: %s (%s).", f0(a$erp2016), f0(a$erp2021), pct(a$pop_growth),
              f0(a$dw_added), pct(a$dw_growth)), tags$br(),
      sprintf("Moved in from elsewhere in Australia: %s. Moved out: %s. Net: %s (%s). Arrived from overseas: %s (%s).",
              f0(a$arrivals), f0(a$departures), f0(a$net_internal), pct(a$net_internal_rate), f0(a$overseas), pct(a$overseas_rate)))
  }
  output$scatter_info <- renderUI({
    h <- input$scatter_hover
    if (is.null(h)) return(p(class = "text-muted small", "Hover over a dot for the council's figures."))
    pt <- nearPoints(view_data(), h, xvar = "dw_growth", yvar = input$outcome, threshold = 10, maxpoints = 1)
    if (!nrow(pt)) return(NULL)
    council_info(pt$code)
  })

  output$stats <- renderUI({
    df <- view_data(); req(nrow(df) > 2)
    s <- wstats(df$dw_growth, df[[input$outcome]], df$erp2016)
    tags$div(
      tags$p(tags$span(style = paste0("font-size: 2rem; font-weight: 600; color:", INK), sprintf("%.2f", s$r)),
             tags$span(class = "text-muted", " correlation")),
      tags$p(tags$strong(paste0("Housing and ", SHORT[[input$outcome]], ": ", strength(s$r), "."))),
      tags$p(class = "small", sprintf(
        "On average, a council whose homes grew 1 percentage point faster than %s had %s %.2f points %s. Differences in housing account for about %.0f%% of the differences between councils in %s (%d councils, larger councils counting more).",
        if (rel()) VIEW_PHRASE[[input$view]] else "another council", SHORT[[input$outcome]], abs(s$slope),
        if (s$slope >= 0) "higher" else "lower", 100 * s$r2, SHORT[[input$outcome]], s$n)))
  })
  output$all_outcomes <- renderPlot({
    df <- view_data(); req(nrow(df) > 2)
    r <- sapply(OUTCOMES, function(v) wstats(df$dw_growth, df[[v]], df$erp2016)$r)
    dd <- data.frame(outcome = factor(names(OUTCOMES), rev(names(OUTCOMES))), r = r, sel = OUTCOMES == input$outcome)
    ggplot2::ggplot(dd, ggplot2::aes(r, outcome)) +
      ggplot2::geom_col(ggplot2::aes(fill = sel), width = 0.6) +
      ggplot2::geom_text(ggplot2::aes(label = sprintf("%.2f", r), hjust = ifelse(r >= 0, -0.15, 1.15)), colour = MUTED, size = 3.6) +
      ggplot2::scale_fill_manual(values = c("FALSE" = "#b7d3f6", "TRUE" = "#2a78d6"), guide = "none") +
      ggplot2::scale_x_continuous(limits = c(-1, 1)) +
      ggplot2::geom_vline(xintercept = 0, colour = MUTED, linewidth = 0.3) +
      ggplot2::labs(x = "Link with growth in homes (correlation)", y = NULL) + theme_dash()
  }, bg = BG)

  absorb_data <- reactive({ df <- base(); df[is.finite(df$people_per_new_dwelling) & df$dw_added >= 100, ] })
  output$absorb <- renderPlot({
    df <- absorb_data()
    ggplot2::ggplot(df, ggplot2::aes(dw_growth, people_per_new_dwelling)) +
      ggplot2::geom_hline(yintercept = stats::weighted.mean(df$pop_per_dwelling_2016, df$erp2016), colour = MUTED, linetype = "dashed") +
      ggplot2::geom_point(ggplot2::aes(size = erp2016, colour = capital), alpha = 0.75) +
      ggplot2::scale_colour_manual(values = GROUP_COLOURS) + ggplot2::scale_size_area(max_size = 9, guide = "none") +
      ggplot2::scale_x_continuous(labels = function(x) pct(x, 0)) +
      ggplot2::coord_cartesian(ylim = c(-2, 6)) +
      ggplot2::labs(x = "Growth in homes, 2016 to 2021", y = "Residents added per home added",
                    caption = "Councils that added at least 100 homes. Values outside -2 to 6 are off the chart.") + theme_dash()
  }, bg = BG)
  output$absorb_info <- renderUI({
    h <- input$absorb_hover
    if (is.null(h)) return(p(class = "text-muted small", "Hover over a dot for the council's figures."))
    pt <- nearPoints(absorb_data(), h, xvar = "dw_growth", yvar = "people_per_new_dwelling", threshold = 10, maxpoints = 1)
    if (!nrow(pt)) return(NULL)
    tags$div(class = "small", tags$strong(pt$lga), sprintf(" (SA4: %s): ", pt$sa4),
             sprintf("%s residents added for %s homes added: %.2f per new home (all homes in 2016: %.2f residents each).",
                     f0(pt$pop_added), f0(pt$dw_added), pt$people_per_new_dwelling, pt$pop_per_dwelling_2016))
  })

  timing <- reactive(lead_lag(base()$code))
  output$timing_verdict <- renderUI({
    ll <- timing(); before <- mean(ll$r[ll$k < 0], na.rm = TRUE); after <- mean(ll$r[ll$k > 0], na.rm = TRUE)
    msg <- if (before > after + 0.1) "In this data, population growth tends to come first and new homes follow."
           else if (after > before + 0.1) "In this data, new homes tend to come first and population growth follows."
           else "In this data, neither clearly comes first."
    tags$p(tags$strong(msg))
  })
  output$timing <- renderPlot({
    ll <- timing()
    ll$lab <- ifelse(ll$k == 0, "Same year", ifelse(ll$k < 0, paste0("Population\n", -ll$k, " yr before"), paste0("Population\n", ll$k, " yr after")))
    ll$lab <- factor(ll$lab, ll$lab)
    ggplot2::ggplot(ll, ggplot2::aes(lab, r)) +
      ggplot2::geom_col(fill = "#2a78d6", width = 0.6) +
      ggplot2::geom_text(ggplot2::aes(label = sprintf("%.2f", r), vjust = ifelse(r >= 0, -0.4, 1.3)), colour = MUTED, size = 3.6) +
      ggplot2::geom_hline(yintercept = 0, colour = MUTED, linewidth = 0.3) +
      ggplot2::scale_y_continuous(limits = c(-1, 1)) +
      ggplot2::labs(x = NULL, y = "Link with that year's growth in homes") + theme_dash()
  }, bg = BG)

  table_data <- reactive({
    df <- base(); df <- df[order(-df$dw_growth), ]
    data.frame(Council = df$lga, SA4 = df$sa4, Region = df$gccsa, `Population 2016` = df$erp2016, `Growth in homes` = df$dw_growth,
               `Population growth` = df$pop_growth, `Moved in (Australia)` = df$arrivals_rate, `Moved out (Australia)` = df$departures_rate,
               `Net moves (Australia)` = df$net_internal_rate, `Arrived from overseas` = df$overseas_rate,
               `Residents per new home` = df$people_per_new_dwelling, `Approximate home count` = ifelse(df$approx, "Yes", ""),
               check.names = FALSE)
  })
  output$table <- renderTable({
    t <- table_data()
    t$`Population 2016` <- f0(t$`Population 2016`)
    for (v in c("Growth in homes", "Population growth", "Moved in (Australia)", "Moved out (Australia)", "Net moves (Australia)", "Arrived from overseas"))
      t[[v]] <- pct(t[[v]])
    t$`Residents per new home` <- ifelse(is.na(t$`Residents per new home`), "", sprintf("%.2f", t$`Residents per new home`))
    t
  }, striped = TRUE, hover = TRUE, spacing = "s", align = "l")
  output$download <- downloadHandler(filename = "housing_test_councils.csv",
                                     content = function(file) write.csv(table_data(), file, row.names = FALSE))
}

shinyApp(ui, server)

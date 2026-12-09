# =============================================================================
# Housing-blend dashboard: Hybrid vs housing-based shares of SA4 growth, FY26-FY30
# =============================================================================
#
# Re-blends Hybrid's LGA growth with the housing pipeline's shares as you move alpha.
#   blended share = alpha * housing share + (1 - alpha) * Hybrid share, applied to the SA4's Hybrid growth,
# so SA4 (and GCCSA) totals always equal Hybrid's. alpha = 0 is Hybrid; alpha = 1 is housing only.
#
# Input: test/outputs/forecast_shares_lga.csv (made by test/housing_forecast_shares.R, which also holds
# the assumptions and the alpha = 0.75 recommendation from the backtest). Nothing else is read.
# Only LGAs with 5,000+ people take part in the blend; SA4-years the script left at Hybrid stay at Hybrid.
#
# Run from the project folder, in R:   shiny::runApp(shiny::shinyAppFile("dashboards/housing_shares_app.R"))
# Needs shiny and ggplot2.

suppressMessages({ library(shiny); library(ggplot2) })
project_root <- local({ d <- normalizePath(getwd()); while (!dir.exists(file.path(d, "model")) && dirname(d) != d) d <- dirname(d); d })
csv <- file.path(project_root, "test", "outputs", "forecast_shares_lga.csv")
if (!file.exists(csv)) stop("Run test/housing_forecast_shares.R first: ", csv, " is missing.")
D <- read.csv(csv, stringsAsFactors = FALSE, colClasses = c(lga_code = "character"))
D <- D[order(D$lga_code, D$fy_ending_june), ]
FYS <- sort(unique(D$fy_ending_june))
BASE_POP <- D$hybrid_pop_start[D$fy_ending_june == min(FYS)]; names(BASE_POP) <- D$lga_code[D$fy_ending_june == min(FYS)]
D$blend_row <- D$rule == "blended"
sa4_key <- paste(D$sa4, D$fy_ending_june)
D$sa4_hybrid_growth <- ave(ifelse(D$blend_row, D$hybrid_growth, 0), sa4_key, FUN = sum)
D$sa4_completions <- ave(ifelse(D$blend_row, D$expected_completions, 0), sa4_key, FUN = sum)

# Blend for a given alpha. Returns D with blended_growth, implied_pop and change vs Hybrid.
blend <- function(alpha) {
  d <- D
  hs <- ifelse(d$blend_row, d$hybrid_growth / d$sa4_hybrid_growth, NA)
  cs <- ifelse(d$blend_row, d$expected_completions / d$sa4_completions, NA)
  d$hybrid_share <- hs; d$housing_share <- cs
  d$blended_share <- alpha * cs + (1 - alpha) * hs
  d$blended_growth <- ifelse(d$blend_row, d$sa4_hybrid_growth * d$blended_share, d$hybrid_growth)
  d$implied_pop <- BASE_POP[d$lga_code] + ave(d$blended_growth, d$lga_code, FUN = cumsum)
  d$change <- d$implied_pop - d$hybrid_pop
  d
}
sa4s <- sort(unique(D$sa4)); states <- sort(unique(D$state))

ui <- fluidPage(
  titlePanel("Hybrid vs housing-based growth shares, FY26 to FY30"),
  sidebarLayout(
    sidebarPanel(width = 3,
      sliderInput("alpha", "Alpha (weight on housing)", min = 0, max = 1, value = 0.75, step = 0.05),
      helpText("0 = Hybrid as published; 1 = housing share only. Backtest best: 0.75 to 1."),
      selectInput("fy", "Financial year (end of)", choices = FYS, selected = max(FYS)),
      radioButtons("measure", "Show", choices = c("Cumulative change in population vs Hybrid (to chosen FY)" = "cum",
                                                   "Growth in the chosen year only" = "yr")),
      selectInput("state", "State", choices = c("All", states)),
      selectInput("sa4", "SA4", choices = c("All", sa4s)),
      checkboxInput("blended_only", "Only LGAs in the blend (5,000+ people, SA4 not left at Hybrid)", TRUE),
      sliderInput("topn", "LGAs in chart", min = 10, max = 40, value = 20, step = 5),
      downloadButton("dl", "Download table (CSV)")
    ),
    mainPanel(width = 9,
      tabsetPanel(
        tabPanel("Biggest movers", plotOutput("movers", height = "620px")),
        tabPanel("SA4 view", uiOutput("sa4_note"), plotOutput("sa4_plot", height = "520px")),
        tabPanel("Table", tableOutput("tbl")),
        tabPanel("Checks", verbatimTextOutput("checks"))
      )
    )
  )
)

server <- function(input, output, session) {
  B <- reactive(blend(input$alpha))
  sel <- reactive({
    d <- B(); y <- as.integer(input$fy); d <- d[d$fy_ending_june == y, ]
    d$value <- if (input$measure == "cum") d$change else {
      prev <- B(); prev <- prev[prev$fy_ending_june == y, ]; d$blended_growth - d$hybrid_growth }
    if (input$state != "All") d <- d[d$state == input$state, ]
    if (input$sa4 != "All") d <- d[d$sa4 == input$sa4, ]
    if (input$blended_only) d <- d[d$blend_row, ]
    d })
  ylab <- reactive(if (input$measure == "cum") paste0("People, end FY", input$fy, ": blended minus Hybrid") else paste0("People, growth in FY", input$fy, ": blended minus Hybrid"))

  output$movers <- renderPlot({
    d <- sel(); d <- d[order(-abs(d$value)), ][seq_len(min(input$topn, nrow(d))), ]
    validate(need(nrow(d) > 0, "No LGAs for this selection."))
    d$label <- paste0(d$lga, " (", d$sa4, ")"); d$label <- factor(d$label, levels = rev(d$label))
    ggplot(d, aes(label, value, fill = value > 0)) + geom_col(show.legend = FALSE) + coord_flip() +
      scale_fill_manual(values = c("TRUE" = "#1baf7a", "FALSE" = "#d6492a")) +
      geom_text(aes(label = format(round(value), big.mark = ","), hjust = ifelse(value > 0, -0.1, 1.1)), size = 3.3) +
      scale_y_continuous(expand = expansion(mult = 0.15)) +
      labs(x = NULL, y = ylab(), title = sprintf("Alpha = %.2f", input$alpha)) + theme_minimal(base_size = 13) })

  output$sa4_note <- renderUI({
    if (input$sa4 == "All") helpText("Choose an SA4 in the sidebar to see Hybrid vs blended population paths for its LGAs.") })
  output$sa4_plot <- renderPlot({
    req(input$sa4 != "All"); d <- B(); d <- d[d$sa4 == input$sa4, ]
    if (input$blended_only) d <- d[d$blend_row | d$in_blend, ]
    top <- unique(d$lga[order(-d$hybrid_pop[d$fy_ending_june == max(FYS)])])[1:min(8, length(unique(d$lga)))]
    d <- d[d$lga %in% top, ]
    long <- rbind(data.frame(lga = d$lga, fy = d$fy_ending_june, pop = d$hybrid_pop, series = "Hybrid"),
                  data.frame(lga = d$lga, fy = d$fy_ending_june, pop = d$implied_pop, series = "Blended"))
    ggplot(long, aes(fy, pop, colour = series, linetype = series)) + geom_line(linewidth = 1) + geom_point() +
      facet_wrap(~lga, scales = "free_y") + scale_colour_manual(values = c(Hybrid = "#2a78d6", Blended = "#d6492a")) +
      labs(x = "Financial year (end of)", y = "Population", title = paste0(input$sa4, ": largest LGAs, alpha = ", sprintf("%.2f", input$alpha))) +
      theme_minimal(base_size = 12) })

  tbl <- reactive({
    d <- sel(); d <- d[order(-abs(d$value)), ]
    data.frame(LGA = d$lga, State = d$state, SA4 = d$sa4, Rule = d$rule,
               Hybrid_pop = round(d$hybrid_pop), Blended_pop = round(d$implied_pop), Change_cum = round(d$change),
               Hybrid_growth_yr = round(d$hybrid_growth), Blended_growth_yr = round(d$blended_growth),
               Hybrid_share = round(d$hybrid_share, 3), Housing_share = round(d$housing_share, 3), Blended_share = round(d$blended_share, 3),
               Pct_completions_on_flat_assumption = round(d$pct_sa4_completions_on_flat_assumption)) })
  output$tbl <- renderTable(head(tbl(), 300), digits = 3)
  output$dl <- downloadHandler(function() sprintf("housing_blend_alpha%.2f_FY%s.csv", input$alpha, input$fy),
                               function(file) write.csv(tbl(), file, row.names = FALSE))

  output$checks <- renderPrint({
    d <- B(); cat("Alpha =", input$alpha, "\n\n")
    for (y in FYS) { x <- d[d$fy_ending_june == y, ]
      cat(sprintf("FY%d: max |SA4 total, blended - Hybrid| = %.2g people; national = %.2g; unstable Hybrid shares in %d SA4s; %.0f%% of completions on flat assumption (national mean over blended LGAs)\n",
                  y, max(abs(tapply(x$implied_pop, x$sa4, sum) - tapply(x$hybrid_pop, x$sa4, sum))), abs(sum(x$implied_pop) - sum(x$hybrid_pop)),
                  length(unique(x$sa4[x$hybrid_share_unstable])), mean(x$pct_sa4_completions_on_flat_assumption[x$blend_row], na.rm = TRUE))) }
    cat("\nTotals equal Hybrid's by construction. Assumptions: see test/housing_forecast_shares.R and test/outputs/forecast_shares_summary.md.\n") })
}
shinyApp(ui, server)

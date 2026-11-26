# Hand-off: hover pop-ups on the results dashboard map

## Goal

In `results_app.R`, hovering over an area on the map shows a pop-up with:

- area name (and the level, e.g. "SA4");
- population for the selected year and method;
- growth for the selected measure (annual, or since the base year);
- that growth broken into its components: **natural increase**, **net internal migration** and **net overseas migration**, as approximate percentages (see "Decision" below).

Also remove Method 2 (Transition rates) from the dashboard, leaving two methods: `1. Linear growth` and `3. Hybrid` (keep those labels and their current colours). Everything else in the dashboard stays as it is.

## Context you need

- Project folder: `/Users/spulick/code/clea2026.04`. R 4.6, packages available: shiny (with bslib), ggplot2, sf, readxl, scales. **leaflet, plotly and ggiraph are not installed.** The user installs packages themselves, so do not add new packages without asking. The plan below needs none.
- `results_app.R` is a self-contained Shiny app (no model code). Today it reads LGA populations from `20261103 CLEA2026.04 - Muni Growth Benchmarks Results.xlsx`, sheets `1.3 Linear Results`, `2.5 Transition Results`, `3.3 Results`, and aggregates LGAs to State, GCCSA, two Cleanaway regions, SA4 and LGA using the region columns in those sheets. Read the whole file before changing it.
- Methods, as labelled in the app today: `1. Linear growth`, `2. Transition rates`, `3. Hybrid`. After this change: `1. Linear growth` and `3. Hybrid` only. Remove Method 2 from `SHEETS`, `METHODS` and `METHOD_COLOURS`; nothing else should refer to it (check the table, line chart, hover text and download).
- `app.R` and `population_growth.R` are a different dashboard and model. Do not touch them.

## Data source change: read everything from v3

The workbook `20261103 CLEA2026.04 - Muni Growth Benchmarks v3.xlsx` (about 17 MB, saved by Excel, so it has calculated values) now contains all the methods, including the components. Its results sheets `1.3 Results` and `3.3 Results` match the Results workbook exactly (checked: max difference 0). Ignore Method 2's sheets (`2.x`). Switch `results_xlsx` to v3 and read both populations and components from it, so there is one source.

- Results sheets used: `1.3 Results` and `3.3 Results` (note: `1.3 Results`, not `1.3 Linear Results`). Same layout as now: header row 10, LGA rows 11 to 558, row 559 is "Australia" (drop it; the existing `^[0-9]+$` code filter already does).
- Read only the ranges you need with `readxl::read_excel(..., range = ...)`. Reading whole sheets of a 17 MB workbook is slow.

### Component columns (model sheets)

Model sheets: `1.2 Model` (Linear) and `3.1 Model` (Hybrid). In both: LGA rows 13 to 560 (548 LGAs, same order as the results sheets), row 561 is "Australia", LGA code in column B, region lookups in D to H. Column J is the GCCSA-adjusted ERP at 30 June 2025 (the 2024-25 base).

Each year is a block of columns. Block start columns: 2025-26 = T, 2026-27 = AD, 2027-28 = AN, 2028-29 = AX, 2029-30 = BH (each 10 columns apart). Offsets within a block differ by sheet:

| Item | 1.2 Model (offset) | 3.1 Model (offset) |
|---|---|---|
| Start population | +0 | +0 |
| Natural increase (persons) | +2 | +2 |
| Net internal migration (persons) | +4 | +5 |
| Adjusted population (after GCCSA scaling) | +5 | +6 |
| Net overseas migration (persons) | +6 | +7 |
| Total (end-of-year) population | +7 | +8 |

Example: Linear 2025-26 natural increase is `1.2 Model` column V; Hybrid 2025-26 net internal migration is `3.1 Model` column Y. Do not hard-code letters per year: compute them from the block start and offset (e.g. `cellranger` style, or `readxl` with a numeric column index). Assert the header text in row 12 matches what you expect before using a column (e.g. "Natural increase", "Net internal migration", "Net overseas migration"; `3.1 Model` says "Natural increase (linear trend)"), so a layout change fails loudly.

**Calibration** (per LGA, per year) = adjusted population − (start + natural increase + net internal migration). Then start + natural increase + internal + overseas + calibration = end population exactly.

## Decision (confirmed by the user): approximate percentages

The GCCSA scaling means the three components alone don't add up exactly to the population change. Show only the three components, each as an approximate percentage of the period's starting population, prefixed with "≈" (e.g. "Natural increase ≈ +0.4%"). Don't show a calibration line, and don't show components in persons. Under the three lines, add a muted note: "Components are approximate: they exclude the GCCSA calibration, so may not add exactly to growth."

The exact growth figure (end ÷ start − 1) stays as the headline number; only the breakdown is approximate. You still compute calibration internally for the startup reconciliation check.

## Implementation steps

1. **Load data (startup).** For each method, build one long table: LGA code, year, start, natural increase, internal, overseas, calibration, end population. Join regions from the results sheet (as today). Check: end population from the model sheet equals the results sheet population for every LGA and year (tolerance 1e-6), and fail at startup if not.
2. **Base year.** v3 has the 2024-25 base (column J, also each method's 2025-26 start). Add 2024-25 to the population table so annual growth exists for 2025-26 and "Growth since" becomes "Growth since 2024-25". Update `base_year`, `shown_years` and the sidebar note accordingly. (Optional but cheap; confirm it doesn't break the small-area threshold, which uses the base year. Keep the threshold on 2025-26 population or switch to 2024-25 and say which in the label.)
3. **Aggregate components.** Sum each component over LGAs in an area, by method and year, alongside the existing `growth` table (same `level`, `method`, `area`, `year` keys). For the "Growth since base" measure, the components are the sums over all years from the first projected year to the selected year. Keep each in persons internally; the pop-up shows each as a share of the period's starting population (these shares plus calibration ÷ start add up to the growth rate).
4. **Hover on the existing ggplot map** (no new packages):
   - `plotOutput("map", hover = hoverOpts("map_hover", delay = 100, delayType = "debounce", nullOutside = TRUE))`.
   - With `geom_sf` + `coord_sf` and data in EPSG:3577 (already the case), `input$map_hover$x/y` are in EPSG:3577 metres. Turn them into a point (`sf::st_sfc(sf::st_point(c(x, y)), crs = 3577)`) and find the area with `sf::st_intersects` against `area_geometry(level)` (the same, possibly state-filtered, geometry the map drew). Cache nothing new; `area_geometry` is already cached.
   - Render the pop-up as a `uiOutput` positioned absolutely over the map card using `input$map_hover$coords_css` (wrap the plotOutput in a `div(style = "position: relative")`; offset the box ~12 px from the cursor; keep it inside the card near the right and bottom edges).
   - Contents: area name (bold), level, method, year; population; growth (selected measure, exact); then natural increase, internal migration and overseas migration, each as "≈ +x.x%" of the period's starting population; then the muted approximation note. Greyed-out small areas: still show the pop-up, with a "below threshold: forecast unreliable" line.
   - Empty or off-map hover: show nothing.
5. **Keep it consistent.** Use the existing `pct()` and number formatting. Text in ink colours (`#2b2b29` / `#5f5e57`), white background, light border and shadow, small font. Don't colour text by series.

## Checks (must pass)

1. Startup reconciliation in step 1 passes for both methods.
2. Australia totals for 2025-26 (sum of all LGAs), which you can also read from row 561 of each model sheet:

   | Method | Start | Natural increase | Net internal | Overseas | Calibration | End |
   |---|---|---|---|---|---|---|
   | Linear | 27,610,313 | 103,479 | −1,176 | 262,500 | −3,124 | 27,971,992 |
   | Hybrid | 27,610,313 | 104,458 | 0 | 262,500 | −5,291 | 27,971,980 |

   (Rounded; Hybrid's internal migration nets to zero nationally because it uses the transition matrix.)
3. For a few areas at each level, start + natural increase + internal + overseas + calibration = end to the person (internal check), and the gap between the pop-up's three percentages and the growth figure equals that area's calibration ÷ start. Expect it to be small nationally (about 0.01 points) but up to about 2 points in some GCCSAs, where the calibration factors range from about 0.98 to 1.02.
4. Run the app and hover over: an SA4 (e.g. Brisbane - West), an LGA, a GCCSA, a greyed-out small LGA, the ocean, and after changing level and method. Confirm Transition rates no longer appears anywhere. No errors or warnings in the log.

## How to run and test

```bash
cd /Users/spulick/code/clea2026.04
Rscript -e 'shiny::runApp(shiny::shinyAppFile("results_app.R"), port = 8766, launch.browser = FALSE)'
```

Run it in the background and open `http://127.0.0.1:8766` in the browser pane. The first map takes about 20 seconds to draw. Test hover with real mouse moves over the map in the browser pane; setting `map_hover` through `Shiny.setInputValue` doesn't reproduce plot hover coordinates. Check the server log for warnings after each interaction.

Notes from earlier work in this session:

- Rscript and Shiny run fine from the user's R library; packages installed into a temp folder can't be loaded (macOS blocks them), so don't try to install test copies.
- The area picker briefly holds the previous level's area after a level change; `area_series()` already has `req(nrow(d) > 0)` for this. Do the same for the hover (no pop-up if the area isn't found at the current level).
- Keep the colour scale logic and the small-area grey-out unchanged.

## Out of scope

- Changing `app.R`, `population_growth.R` or any workbook.
- New packages (leaflet, plotly, ggiraph) unless the user agrees.

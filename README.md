# CLEA2026.04 municipal growth benchmarks

Run everything from this folder (the one containing `model/`). Scripts find their files from here.

```
model/          The Hybrid model: "... Muni Growth Benchmarks v3.xlsx" (sheets 3.1-3.3) and "hybrid growth.csv"
dashboards/     results_app.R  Shiny dashboard of the model results
                  shiny::runApp(shiny::shinyAppFile("dashboards/results_app.R"))
maps/           plotting.R     static growth maps for slides (edit the settings, then run)
  output/         PNGs saved by plotting.R (maps and legends)
data/           Inputs
  raw/            raw tables (ABS, Budget, Census migration, concordances)
  shapefiles/     LGA, SA4 and GCCSA boundaries
  lga_to_sa4.csv  LGA to SA4 lookup
forecasts/      FY28-30 forecast workbook (Health, C&I, Muni) - current version
docs/           Reports and hand-off notes; restructure_log.txt lists every file moved
archive/        Superseded work, kept for reference
  workbooks/      earlier workbook/CSV versions
  scripts/        old R/Python models and dashboard (app.R, population_growth.R, ...)
  outputs/        maps and tables from the old dashboard
```

Python tooling (`pyproject.toml`, `uv.lock`, `.venv`) stays at the top level.

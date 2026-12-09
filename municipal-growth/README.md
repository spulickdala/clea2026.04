# Municipal growth benchmarks

Run the municipal growth workflows from this folder, which contains `model/`. From the repository root, launch the results dashboard with these commands.

```sh
cd municipal-growth
Rscript -e 'shiny::runApp(shiny::shinyAppFile("dashboards/results_app.R"))'
```

| Folder | Contents |
| --- | --- |
| [model](model/) | Hybrid growth CSV and municipal growth and dwelling benchmark workbooks |
| [dashboards](dashboards/) | Shiny apps for benchmark results, demographic and housing model comparisons, and housing analysis |
| [maps](maps/) | Map scripts and exported PNGs in `output/` |
| [data](data/) | ABS, budget, migration and dwelling inputs, boundary files and LGA-to-SA4 lookup |
| [forecasts](forecasts/) | FY28–30 forecast workbook for Health, C&I and Municipal |
| [test](test/) | Housing pipeline, backtests, forecast allocation scripts and their outputs |
| [docs](docs/) | Methodology, reports and handoff notes |
| [archive](archive/) | Superseded workbooks, scripts and outputs |

Git ignores the Excel workbooks. For the Python tools, run `uv sync` from this folder to set up the environment from `pyproject.toml` and `uv.lock`.

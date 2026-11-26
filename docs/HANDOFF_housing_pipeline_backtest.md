# Hand-off: housing pipeline and backtest (R)

## Goal

Find out whether the housing pipeline predicts **where population growth goes within an SA4** better than the current forecasts do. Then, only if it does, produce a housing-based split of growth for FY26 to FY30.

Three phases. Stop after phase 2 and report to the user before starting phase 3.

1. **Pipeline.** Turn ABS building approvals into expected dwelling completions by LGA, using ABS abandonment rates and approval-to-completion times.
2. **Backtest.** Use the pipeline to predict each LGA's share of its SA4's population growth over 2021 to 2025. Compare with simple alternatives, scored against actual ERP.
3. **Forecast (only if phase 2 passes).** Housing-based shares of SA4 growth for FY26 to FY30, compared with the Hybrid forecasts.

## Why (context from the user's earlier work)

- The Hybrid model (Muni forecasts) shares growth between LGAs using where people moved in 2016 to 2021 (2021 Census). The user wants forecasts to reflect where people can go *next*: where homes are being built.
- A first test, `dashboards/housing_test_app.R` (data from `test/prepare_housing_test.R`), found that over 2016 to 2021, within the same SA4:
  - LGA growth in dwellings correlates 0.89 with population growth and 0.83 with net internal migration;
  - but population growth tended to come *before* dwelling growth.

  So the open question is prediction: does the pipeline, known in advance, tell you where growth goes next? That is what this task tests.
- The user is wary of false precision from stacking assumptions at LGA level. Keep every assumption visible, few in number, and sourced. Prefer simple methods and report uncertainty honestly.

## Ground rules

- Work in R, from the project folder `/Users/spulick/code/clea2026.04`. Read `README.md` first.
- Packages available: readxl, sf, ggplot2, shiny (and base R). Don't add packages without asking the user, who installs packages themselves.
- Don't change any workbook (`model/`, `forecasts/`) or the existing dashboards.
- Put scripts in `test/` and outputs in `test/outputs/`. Suggested scripts:
  - `test/housing_pipeline.R`
  - `test/housing_backtest.R`
  - `test/housing_forecast_shares.R` (phase 3)
- Australian English in any written output.

## Data

### Approvals: `data/dwellings/lga_YYZZ_formatted.csv`

ABS Building Approvals by LGA, one file per financial year from 2018-19 (`lga_1819`) to 2025-26 (`lga_2526`). Monthly from July 2018 to June 2026. `LGA metadata YYYY-YY.xlsx` holds the codebook for each year.

- **Columns:** `app_month` (yyyy-mm), `own_sector`, `type_work`, `type_bld`, `lga_code`, `dwl` (dwellings approved), `val`. Column **order and case differ between years** (`LGA_code` in 2018-19, `lga_code` later). Read by name, case-insensitively.
- **Blank rows:** some files (2019-20, 2022-23) contain blank rows. Drop them.
- **Rows to use:**
  - `own_sector == 9` (total sectors). Using 1 and 5 as well would double count.
  - `type_work == 1` (new). The ABS lag and abandonment data are for new dwellings. Report separately how many dwellings come from other work types, and leave them out.
- **Dwelling types:** use the detailed codes and map them to the three types in the ABS lag tables. Never use the total codes (100, 120, 130, 150, 850, 999) alongside detailed ones, because that double counts.

  | Type | `type_bld` codes |
  |---|---|
  | Houses | 110 |
  | Townhouses | 121, 122 (semi-detached, row, terrace, townhouses) |
  | Apartments | 131, 132, 133, 134 (134 exists from 2020-21) |

  Check that the detailed codes sum to the totals (120, 130, 100) before relying on them.
- **Non-LGA codes:** `lga_code` 0 is Australia, and some short codes are states or other aggregates. Drop anything that isn't a real LGA code.
- **Boundaries change between years.** The 2018-19 file uses July 2018 LGAs, and later files use later editions (2025-26 uses the 2025 update). The model uses 2025 LGA codes. For every year, list codes not in the 2025 list and handle them explicitly:
  - most are unchanged;
  - 2021-to-2025 changes are covered by `data/raw/LGA_Correspondence.xlsx`. Use column 6 ("LGA_NAME_2025 (matched via code)"). Columns 4 and 5 are **not** row-aligned with columns 1 and 2;
  - for 2018 to 2020 codes, check the few changes by name, and report anything you can't map, with its dwellings.
- **Validation:** state totals should match ABS published state approvals. National new houses are about 9,000 to 10,000 a month in 2024-25 (`lga_code` 0, type 110).

### Lags and attrition: ABS *Building Activity, Australia* (released 7 October 2026)

| File | Tables | Unit |
|---|---|---|
| `Building Activity Abandonment rates for new dwellings.xlsx` | Abandoned dwellings; abandonment rate (% of approved dwellings), by financial year, by state and nationally by type (new houses, new other residential) | Percent |
| `Building Activity Average dwelling commencement times.xlsx` | Average approval-to-commencement time, by financial year, state; sheets for new houses, townhouses and apartments | Quarters |
| `Building Activity Average dwelling completion times.xlsx` | Average commencement-to-completion time, by financial year, state; sheets for new houses, townhouses and apartments | Quarters |

- Data start in row 7, with headers in row 6 (Financial Year, then the states).
- The sheets have up to about 167 rows. Read the whole sheet: there may be further blocks below (for example abandonment by state and type, or by time in pipeline). List what's there before choosing what to use.
- The abandonment table covers only NSW, VIC, QLD, SA and WA by state. Use the national rate by type for TAS, NT and ACT, and say so.
- These are averages for dwellings completed in each year, not full distributions. Treat total lag = commencement time + completion time, in quarters.

### Existing inputs to reuse

| Input | Location | Notes |
|---|---|---|
| ERP by LGA, 2001 to 2025 (2025 boundaries) | `data/raw/LGA_RegionalPopulation_2025_1.xlsx` | Columns `Estimated resident population YYYY` |
| LGA to SA4 and GCCSA, as used in the forecasts | `model/20261103 CLEA2026.04 - Muni Growth Benchmarks v3.xlsx`, sheet `3.1 Model`, range `A13:F560` | B = LGA code, E = SA4, F = GCCSA. Read with an explicit range, because readxl otherwise skips the empty column A and shifts columns |
| LGA dwelling stock, June 2016 to June 2022 | `test/housing_test.rds` (`lgas`, columns `dw2016` to `dw2022`; flags `approx`, `small`) | From ABS estimated dwelling stock by SA2. LGAs with `approx = TRUE` have rough counts (SA2s split by land area) |
| Hybrid forecasts by LGA, FY26 to FY30 | v3 `3.1 Model` (components) and `3.3 Results`; or `forecasts/261110 ... v4.xlsx` sheets `3E` and `3G` | Confirm v3 and v4 agree before using either |

## Phase 1: pipeline (approvals to expected completions)

1. Build monthly approvals by LGA (2025 codes) × type, July 2018 to June 2026, then quarterly.
2. For each state × type × approval quarter:
   - completion share = 1 − abandonment rate (state rate where available, otherwise the national rate by type; use the rate for the year of approval, or the latest year if beyond the data);
   - total lag = commencement time + completion time (quarters), for the year of approval, or the latest year if beyond the data.
3. Spread each quarter's approvals into completions over a window around the lag. Default: a symmetric triangular spread, ±2 quarters around the mean lag, rounded to whole quarters, weights summing to 1. Make the spread a parameter, and document it as an assumption: ABS gives averages, not distributions.
4. Expected completions by LGA × type × quarter, then by financial year.
5. **Validate against observed dwelling stock change.**
   - Compare expected completions with the change in ABS estimated dwelling stock by LGA (`test/housing_test.rds`) for the years both cover. Approvals start July 2018, so completions are only fully covered from about FY21; use FY21 and FY22, and say so.
   - Report the national total, by state, and the LGA-level correlation and weighted error.
   - Expect stock change to be lower than completions, because of demolitions. Report the gap by state as an implied demolition rate rather than forcing a fit.
6. **Outputs:**
   - `test/outputs/pipeline_completions_lga.csv`: LGA × type × FY, approvals, expected completions, and how much of each FY's completions comes from approvals already observed;
   - `test/outputs/pipeline_parameters.csv`: every rate and lag used, by state × type × year, with its source.

## Phase 2: backtest (does the pipeline predict where growth goes?)

**Target:** each LGA's share of its SA4's population growth from June 2021 to June 2025 (ERP). Use LGAs with at least 5,000 people. Drop SA4s with only one such LGA. Weight by population when summarising. Also run within GCCSA (which matches how the forecasts are calibrated), as a secondary result.

**Predictors.** Each gives each LGA a share of its SA4:

| Name | What it uses | What it represents |
|---|---|---|
| A. Momentum | LGA's share of SA4 population growth, June 2016 to June 2021 | Roughly what the Census-based Hybrid assumes (past patterns continue) |
| B. Size | LGA's share of SA4 population, June 2021 | A naive baseline |
| C. Pipeline, as known in mid-2021 | Expected completions FY22 to FY25 from approvals up to June 2021 only, plus an assumption for later approvals (each LGA's average monthly approvals over the 12 months to June 2021, held flat) | A genuine forecast: only information available at the time |
| D. Pipeline, full hindsight | Expected completions FY22 to FY25 from all approvals | The best housing could do (an upper bound, not a forecast) |
| E. Blends | (1 − α) × A + α × C, for α = 0, 0.25, 0.5, 0.75, 1 | How much weight housing deserves |

For C and D, the share is completions ÷ the SA4's total completions. Optional sensitivity: weight completions by type with a residents-per-dwelling parameter (houses, townhouses, apartments). Default to equal weights, and report whether different weights change the ranking. Don't invent values. If you use them, derive them from data available in the project, or ask the user.

**Scoring:**
- population-weighted mean absolute error of shares (percentage points);
- weighted correlation between predicted and actual shares;
- the share of LGAs where C beats A.

Report by SA4 type (capital city versus rest of state) and by year range (2021–23 and 2023–25 separately, because the COVID rebound affects the first).

**Things to flag:**
- 2021 to 2025 includes post-COVID migration swings, so momentum may look worse than usual.
- ERP between Censuses is an ABS estimate.
- Small and `approx` LGAs.

**Outputs:**
- `test/outputs/backtest_scores.csv`;
- `test/outputs/backtest_lga.csv`: actual and predicted shares by predictor;
- `test/outputs/backtest_summary.md`: plain-language findings, the best α, the main caveats, and a clear recommendation (go to phase 3 or not).

**Stop here.** Send the user the summary and wait for a decision.

## Phase 3: forecast shares, FY26 to FY30 (only if the user approves)

- Expected completions FY26 to FY30 from approvals to June 2026. For quarters beyond the observed pipeline, use the same flat-average assumption as predictor C, with the averaging window as a parameter (default 12 months). Report the share of each year's completions that rests on that assumption.
- Housing share of SA4 growth by LGA × FY. Blend it with Hybrid's shares using the α chosen in phase 2.
- **Output:** `test/outputs/forecast_shares_lga.csv`. For each LGA × FY: Hybrid's population and its share of SA4 growth; the housing share; the blended share; and the implied population if the SA4's total growth is kept at Hybrid's (so SA4 and GCCSA totals don't change).
- Plus a short summary of the 20 LGAs that move most against Hybrid. Don't put it into the Excel model; the user will decide that.

## Checks (print them and include them in the summaries)

1. Approvals: detailed type codes sum to the totals; no double counting across sectors; state totals look plausible against ABS published figures.
2. Every approvals LGA code is mapped to a 2025 code or listed as unmapped, with its dwellings.
3. The pipeline conserves dwellings: completions + abandoned + still in the pipeline at the end = approvals.
4. Backtest shares sum to 1 within each SA4, for actuals and every predictor.
5. Phase 3: SA4 totals equal Hybrid's in every FY.

## Out of scope

- Changing the Excel model, the dashboards or the maps.
- New data sources beyond those listed. If something essential is missing (for example an earlier approvals year), ask the user.
- Census dwelling or occupancy tables. Not needed for share-based tests.

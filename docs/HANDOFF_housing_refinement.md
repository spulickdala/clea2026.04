# Hand-off: housing-led refinement of the Hybrid population model (Excel)

## Goal

Refine the Hybrid (Muni) model so that where people go over FY26 to FY30 reflects where new homes are being built, not only where people moved in 2016 to 2021.

1. Project dwelling stock by LGA and dwelling type from ABS building approvals: approvals → attrition → lagged completions → stock, less demolitions.
2. Turn stock into a housing-led population (dwellings × occupancy × residents per dwelling, by type).
3. Use it to redistribute **net internal and overseas migration** between LGAs within each GCCSA. GCCSA totals stay exactly as in Hybrid. This is a refinement of Hybrid, not a new method.

Build it in Excel, with live formulas, so the client can update and audit it.

## Principles (from the user)

- **Few data sources.** The client must be able to update the model after delivery. Only ABS building approvals should need regular updating. Everything else is static or an assumption.
- **Dwelling types treated separately.** Each type has its own completion share, lag, demolition rate and residents per dwelling.
- **A refinement of Hybrid.** With the refinement weights at 0, the refined results must equal Hybrid exactly.

## Base workbook

Start from the live workbook `forecasts/261110 CLEA2026-04 Growth benchmark forecasts FY28-30 v4.xlsx`. Its Muni section is Hybrid only and self-contained:

- **Inputs:** `I1 Assumptions`, `I3 Region mapping`, `I7 Muni LGA data`, `I8 Muni geography`, `I9 Muni mapping`, `I10 Muni budget pop`, `I11 Muni Census migration`, `I12 Muni transition root`.
- **Calculations:** `3A Muni LGA base`, `3B Muni budget`, `3C Muni 5yr rates`, `3D Muni annual rates`, `3E Muni model`, `3F Muni calibration`, `3G Muni LGA results`, `3H Muni regions`.

`3E Muni model` has explicit columns for each year: start population, natural increase, internal departures and arrivals, net internal migration, start + NI + NIM, calibration factor, adjusted population, net overseas migration and end population. `3G` results match the v3 Hybrid model (for example, Albury reaches 62,954 in FY30 in both).

**Confirm with the user before building:** save a copy as a new Muni-only workbook (suggested name `forecasts/2611xx CLEA2026-04 Muni housing refinement v1.xlsx`). In it, remove the Health and C&I sections and their inputs (`1*`, `2*`, `I2`, `I4`, `I5`, `I6`). Remove or trim `Outputs`, `Comparison` and `Checks` to the Muni parts. Trace formula references first, and only delete a sheet when nothing kept refers to it. The alternative is to add the new sheets straight into v4. Ask which the user wants.

## Tooling and Excel gotchas

- Build with a Python script using openpyxl (the project's `pyproject.toml` / `uv` environment). Keep the script in the repo (for example `model/build_housing_workbook.py`) so the build is repeatable. Never edit the original v4 file in place.
- openpyxl drops cached values, so set `wb.calculation.fullCalcOnLoad = True`; the user opens and saves the file in Excel to calculate it. It can also drop charts, images and some add-in parts. Check the saved copy for missing features against the original, and report anything lost.
- Write newer Excel functions with their `_xlfn.` prefix (for example `_xlfn.XLOOKUP`), or Excel shows `#NAME?`. Avoid volatile functions (OFFSET, INDIRECT) on large ranges; prefer INDEX. Avoid dynamic-array-only behaviour unless written as an array formula.
- Match the workbook's existing conventions: sheet naming (`3I ...`, `I13 ...`), header layout, the legend colours for inputs, number formats, and one header row with notes above it.
- Verify values with an independent Python calculation (the build script can compute the same numbers). Ask the user to open the file in Excel and send back the check results, or read values from Excel if they agree to that.

## Data sources (keep to these)

| # | Source | New input sheet | Used for | Client updates |
|---|---|---|---|---|
| 1 | ABS *Building Approvals, Australia*: dwelling units approved by LGA, by type (houses, other residential), monthly | `I13 Dwelling approvals` (pasted as downloaded) | Pipeline of new dwellings | Each release |
| 2 | ABS *Census of Population and Housing, 2021*, LGA tables: private dwellings by structure (occupied and unoccupied), and persons in occupied private dwellings by structure | `I14 Census dwellings` | Base stock, occupancy, residents per dwelling, by type | Static until 2026 Census results |
| 3 | ABS *Building Activity, Australia*: dwelling units completed by state and type, quarterly | `I15 Building activity` | Estimating completion shares and lags only | Optional, occasionally |

The user is adding these files to `data/dwellings_data/`. Inspect what's there before designing the input sheets, and report anything missing rather than downloading it. If approvals are only available by SA2, an SA2-to-LGA correspondence would be a fourth source: ask the user first.

**2021 LGA boundaries:** Census 2021 data is on 2021 LGAs; the model uses 2025 LGAs. Check whether `I8 Muni geography` or `I9 Muni mapping` already holds a 2021-to-2025 correspondence. If not, use `data/raw/LGA_Correspondence.xlsx` (an existing project input).

## Dwelling types

| Model type | Approvals category | Census dwelling structure |
|---|---|---|
| Houses | Houses | Separate house |
| Other dwellings | Other residential | Semi-detached, row, terrace, townhouse; flat or apartment; other dwelling |

Lay sheets out so a third type could be added later. Don't build three now; ask the user if the approvals data allows a finer split.

## Assumptions (new block in `I1 Assumptions`, or a new `I16 Housing assumptions` sheet)

Every assumption sits in one place, in the input colour, with its source.

| Assumption | By | Default |
|---|---|---|
| Completion share (share of approvals completed) | state × type | Estimated on sheet 3I (below) |
| Mean lag, approval to completion (quarters) | state × type | Estimated on sheet 3I |
| Lag spread (quarters either side of the mean, spread evenly) | type | 2 |
| Demolition rate (% of stock a year) | type | **User to decide; 0 until given** |
| Change in residents per dwelling (% a year) | type | 0 |
| Post-pipeline approvals window (months averaged after the last observed approvals) | global | 12 |
| Refinement weight α | global | 0.5 |
| Overseas weight β | global | 0.5 |

## New calculation sheets (section 3, after 3H)

| Sheet | What it does |
|---|---|
| `3I Muni completion parameters` | From `I15`, by state and type: completion share = completions ÷ approvals over a long window (for example 10 years). Also a table of correlations between completions and approvals lagged 0 to 12 quarters (CORREL); the mean lag is the lag with the highest correlation. These feed the assumptions as defaults, and the user can override them. |
| `3J Muni approvals` | `I13` reshaped to LGA rows × quarter columns, one block per type (SUMIFS). From about 2017 (enough history for the lag window) to the latest release. Then the post-pipeline assumption: each later quarter = the average of the last N months of approvals ÷ 3 × 3. Flag observed and assumed columns with a row above the headers. |
| `3K Muni completions` | Completions by LGA × type × quarter = completion share × SUMPRODUCT(lag weights, approvals in the lag window). Store the lag weights reversed in a row above the block so the formula copies across with relative references. Sum to financial years. Split each year's completions into those from observed approvals and those from assumed approvals. |
| `3L Muni dwelling stock` | Base stock at 30 June 2025 = Census 2021 dwellings (converted to 2025 LGAs) + completions from Census night (August 2021) to June 2025 − demolitions. Then for FY26 to FY30: end stock = start stock + completions − demolition rate × start stock, by type. |
| `3M Muni housing-led population` | Capacity = Σ over types of stock × occupancy rate × residents per dwelling (2021 Census ratios, with the optional trend). Scaling factor k = Hybrid opening population (30 June 2025, `3E`) ÷ capacity at 30 June 2025, per LGA. Housing-led population = k × capacity, by year. |
| `3N Muni refined model` | The refinement, year by year, per LGA, within each GCCSA (see "Method" below). |
| `3O Muni refined results` | Same layout as `3G`, from `3N`. |
| `3P Muni refined regions` | Same layout as `3H`, from `3O`. |
| `3Q Muni refinement comparison` | Refined against Hybrid by LGA and Cleanaway region: population and growth difference, completions, and the top 20 LGAs by difference. |

Add the new checks to `Checks` (or a Muni checks sheet if `Checks` is removed).

## Method: the refinement (sheet 3N)

For each year and LGA, take from `3E` (Hybrid): start population S, natural increase N, net internal migration I, net overseas migration O, and calibration C = adjusted population − (S + N + I). Hybrid's net migration is M_b = I + O + C, and its end population is S + N + M_b.

1. **Natural increase** on the refined start population, at Hybrid's rate: N_r = (N ÷ S) × S_r. In year one, S_r = S.
2. **Housing-implied net migration:** M_h = housing-led population (end of year, `3M`) − (S_r + N_r).
3. **Rescale within the GCCSA** so that the sum of M_h over the GCCSA's LGAs equals the GCCSA's Hybrid total of M_b + N − N_r. This keeps the GCCSA end population exactly equal to Hybrid's.
4. **Refined net migration:** M_r = (1 − α) × M_b + α × M_h (rescaled).
5. **Overseas migration:** O_r = the GCCSA's Hybrid NOM × [(1 − β) × the LGA's NOM share (`3A`) + β × the LGA's share of the GCCSA's completions that year]. Internal migration including calibration = M_r − O_r.
6. **End population:** S_r + N_r + M_r. This becomes next year's S_r.
7. **Other Territories** (no GCCSA projection): leave as Hybrid.

## Checks (on the checks sheet, each showing pass or fail)

1. With α = 0 and β = 0, refined population equals Hybrid (`3G`) for every LGA and year.
2. For any α and β, each GCCSA's population and NOM equal Hybrid's every year.
3. Stock identity each year: end = start + completions − demolitions.
4. Housing-led population at 30 June 2025 equals Hybrid's opening population for every LGA.
5. Estimated completions summed by state, against actual ABS completions (`I15`) for FY22 to FY25: show the gap by state and type, and flag any over 10%.
6. No negative populations. List LGAs where refined growth to FY30 differs from Hybrid by more than 5 percentage points, for the user to sense-check.
7. Each year, the share of completions resting on the post-pipeline assumption.

## Decisions still open (ask the user; don't decide)

1. A new Muni-only workbook, or new sheets added straight into v4.
2. The demolition rate by type (placeholder 0).
3. The α and β to use for reporting.
4. Whether to split "other dwellings" further, if the approvals data allows.
5. The post-pipeline approvals window (12 months by default).
6. Whether residents per dwelling should trend down (default no).

## Out of scope for this task

- The dashboard, maps and reports.
- The backtest to choose α (next step, designed below). Leave room for it: keep the completions calculation general enough to run over earlier years.

## Next step: backtest design (not part of this build)

Purpose: find the α that best explains where population growth actually went, over as many years as the data allows.

- **Actuals:** ERP by LGA for every year from 2001 to 2025 is already in `data/raw/LGA_RegionalPopulation_2025_1.xlsx` (and `I7`), on 2025 boundaries. No new source needed.
- **Housing signal:** the same approvals → completions method, run over earlier years. This needs approvals history back to roughly 2008 for windows from 2011. Check how far back the ABS LGA (or SA2) approvals series goes and on which boundaries; older years may be on earlier LGA boundaries.
- **Avoid needing older Census dwelling data:** test growth, not levels. For each window, predicted population growth from housing = completions × occupancy × residents per dwelling (2021 Census ratios, by type). Compare each LGA's predicted share of its GCCSA's growth with its actual share from ERP.
- **Windows:** 2011-16, 2016-21 and 2021-25, or annual windows pooled, weighting LGAs by population.
- **Fair comparison with Hybrid:** the 2021 Census transition matrix describes moves over 2016 to 2021. So it is only a genuine out-of-sample predictor for 2021 to 2025. Using it to "predict" 2016-21 would use information from that period. For earlier windows, either compare housing-led against a simple baseline (each LGA keeps its share of growth from the previous window), or add the 2016 and 2011 Census migration tables, which would be new sources. Ask the user.
- **Components:** natural increase and migration by LGA are only in the current file from 2021-22. The growth-share test above doesn't need them. Splitting migration into internal and overseas for earlier years (to test β) would need older Regional population releases. Ask before adding.
- **Output:** error by α (for example 0, 0.25, 0.5, 0.75, 1) for each window, so the user can see whether one α works consistently or the best value drifts over time.
- Any other data source, such as state housing supply forecasts.

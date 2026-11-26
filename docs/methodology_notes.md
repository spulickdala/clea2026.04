# Muni + Dwelling dashboard: methodology notes

Files: `dashboards/muni_app.R` (dashboard), `dashboards/muni_model.R` (model and backtest),
`model/261116 CLEA2026-04 Muni + Dwelling Growth Benchmark.xlsx` (inputs).

## 1. What the model does

Every LGA (548) is stepped forward one financial year at a time, from the opening population at
30 June 2025 (adjusted ERP, sheet 3A) to 2029-30. Each year:

1. **Natural increase**: linear trend fitted to the four actual years 2021-22 to 2024-25
   (same as Excel FORECAST.LINEAR), extended one year at a time.
2. **Net internal migration (NIM)**: from the annual transition matrix (3D). This is the only
   step that differs between methods.
3. **Calibration**: start + natural increase + NIM is scaled within each GCCSA so it equals the
   budget population target (3B/3F).
4. **Net overseas migration (NOM)**: each LGA's share of its GCCSA's NOM, times the budget NOM
   for the GCCSA. Added after calibration.

Natural increase, NOM and calibration are identical in every method. The hybrid run reproduces the
workbook's sheet 3E to within 2e-9 persons; the app checks this at startup and refuses to start if it
does not.

**Annual transition matrix (3D).** The 2021 Census gives a 5-year origin-destination matrix (3C). The
workbook takes its exact fifth root (I12) to get a one-year matrix, sets small negative entries to zero
and rescales each row to 100%. The matrix is from the 2016-21 period, so it predates the backtest window.

## 2. The hybrid method

Departures from LGA i = start population x (1 - its annual stay rate). Arrivals into LGA j = sum over
origins of start population x transition rate. NIM = arrivals - departures. Nationally NIM sums to zero.

## 3. The gravity methods

Departures are kept exactly as in the hybrid. Only where leavers go changes.

- Target arrivals for LGA j = (1 - gamma) x hybrid arrivals + gamma x total departures x (uplift_j / total uplift).
  So gamma is the share of internal arrivals allocated purely by new dwelling capacity. gamma = 0 is the
  hybrid; gamma = 1 is 100% indicator-driven. Targets sum to total departures by construction.
- The flows are then balanced with RAS (iterative proportional fitting): scale rows to match departures,
  scale columns to match target arrivals, repeat until the margins agree (tolerance 1e-9, at most 500
  iterations; it typically converges in under 100). Zero cells in the base matrix stay zero, so people
  only move along routes seen in the Census. The diagonal (staying put) is left out of the balancing.
- Uplift is in persons (residents). It is the indicator the first version expressed as uplift / ERP; that
  ratio times ERP is just uplift, so the blend uses uplift directly.

**Indicators (what "uplift" means)**

| Indicator | Definition |
|---|---|
| Pipeline uplift (3J) | Approvals lagged to completions (approval-to-commencement and commencement-to-completion times, ABS Building Activity) less abandonment rate, by dwelling type, x 2021 Census residents per dwelling for the LGA's SA4 and type (fallback: all-SA4 average). Summed over houses, townhouses, apartments. |
| Approvals x residents per dwelling (simple) | Same financial year's approvals x the same residents per dwelling. No lags, no abandonment. Forecast approvals use the workbook's linear trend (3I). |

**Methods in the dashboard**

| Method | Indicator | Gamma |
|---|---|---|
| Hybrid | none | 0 |
| Gravity: fixed indicator | pipeline uplift for 2025-26, used every year | user input (blank = 1) |
| Gravity: rolling indicator | pipeline uplift for each year | user input (blank = 1) |
| Gravity: fitted gamma | pipeline uplift, rolling | fitted by backtest (0.085) |
| Gravity: approvals (simple) | approvals x residents per dwelling, rolling | fitted by backtest (0.074) |

## 4. The backtest

**Question tested:** does adding a dwelling-capacity signal improve prediction of where people actually
moved?

**Design (one step ahead):**
- Years 2021-22, 2022-23, 2023-24, 2024-25 (four years).
- For each year, start from the *actual* ERP at 30 June of the prior year, apply the model's NIM step, and
  compare with *actual* NIM from ABS (internal arrivals minus internal departures, sheet I7).
- Indicator for each year uses that year's uplift (rolling variant). 548 LGAs x 4 years = 2,192 observations.
- We test NIM only, not total population, because natural increase and NOM are the same in every method and
  actual NOM/NI are isolated by the ABS data.
- Restarting from actual ERP each year tests one year ahead and avoids compounding errors. It does not test how
  well the model holds up over five years.

**Metrics**
- **RMSE** = square root of the mean of (predicted NIM - actual NIM)^2, in persons per LGA-year.
  It squares errors, so large misallocations (a big LGA wrongly receiving or losing thousands) count most.
  It is the loss used to fit gamma.
- **MAE** = mean absolute error, in persons. Treats all errors linearly, so it is less sensitive to a few
  large LGAs. Reported alongside to check the result is not an artefact of the loss.
- For scale: actual NIM per LGA-year has a mean absolute value of 442 persons (median 69, standard
  deviation 1,069). Large values are concentrated in big LGAs, which is why RMSE (about 600) is above MAE (about 260).

**Fitting gamma:** one-dimensional minimisation of RMSE over gamma in [0, 1] using R's `optimize()` (golden
section search with parabolic interpolation), tolerance 0.005. One parameter and 2,192 observations, so
overfitting is limited.

**Results (persons per LGA-year)**

| Method | gamma | RMSE | MAE |
|---|---|---|---|
| Hybrid | 0 | 646 | 270 |
| Pipeline uplift, fitted | 0.085 | 607 | 258 |
| Approvals x residents per dwelling, fitted | 0.074 | 615 | 262 |
| Pipeline uplift, gamma = 0.2 | 0.2 | 676 | 280 |
| Pipeline uplift, gamma = 1 | 1 | 2,447 | 945 |

**Robustness (leave-one-year-out):** fit gamma on three years, test on the fourth, repeat for each year.
Fitted gammas were stable (pipeline 0.077 to 0.099; simple 0.064 to 0.084). Out-of-sample RMSE was 610 for
the pipeline and 618 for the simple indicator, against 646 for the hybrid. So the improvement survives
out-of-sample.

## 5. Likely questions and answers

**Does housing predict where people move?** Yes, but only a little on top of the base matrix. Actual NIM
rates correlate 0.50 with uplift per resident, but the hybrid's predictions already correlate 0.39 with it,
because the 2016-21 matrix encodes that people went to places that kept building. The hybrid's remaining
error is weakly related to uplift (correlation 0.12, slope about 0.095, t = 4.4, R-squared 1.3%, positive in
all four years). Adding the signal cuts RMSE about 6%.

**Why not use 100% of the indicator?** The backtest rejects it. At gamma = 1 RMSE is about four times the
hybrid's (2,447 vs 646), because uplift is lumpy and noisy (approvals-based, zero in many small LGAs in a given
year) and it ignores that people move to places for jobs, prices and amenity too.

**Why is gamma so small (about 0.08)?** About 8% of internal arrivals are best allocated by new capacity;
the rest follow historical flows. It reflects that supply is only a partial, indirect driver of migration.

**Why a blend, not base + gamma x indicator?** The blend keeps total arrivals equal to total departures
with no rescaling, bounds gamma to 0-1, and has a direct reading (a share). The additive form fitted
equally well (RMSE 605) but needed a rescaling step. The original multiplicative form (base arrivals x
indicator^beta) fitted slightly worse (RMSE 611 at its best, beta about 0.1) and at beta = 1 gave zero-uplift LGAs no arrivals at all.

**Why does the simple indicator do almost as well as the pipeline?** The extra lag and abandonment
modelling adds about 8 persons of RMSE improvement (607 vs 615), probably within noise. I have not tested why; one possible reason is that approvals and lagged completions
are strongly related at LGA-year level.
I tested same-year approvals only; a one-year lag has not been tested.

**Is the backtest out-of-sample?** The census matrix (2016-21) predates the test window. Gamma is fitted on
the same four years it is scored on, but the leave-one-year-out check gives the same answer.

**Does the backtest validate five-year forecasts?** No. It tests one year ahead from actual ERP. Errors
compound over the forecast, and the forecast years use approvals and trend extensions rather than actuals.

## 6. Known limitations

- Uplift is a supply measure, not occupancy or demand. It excludes demolitions and vacancy.
- Small LGAs have lumpy approvals; many have zero uplift in a given year. At high gamma they lose arrivals.
- Residents per dwelling is a 2021 Census average by SA4 and type, applied to every LGA in the SA4.
- 2021-22 to 2024-25 uplift is itself an estimate (lagged approvals), not observed completions.
- The base matrix reflects 2016-21 migration, including pandemic-era patterns.
- Gravity is zero-sum nationally: extra arrivals in high-uplift LGAs come out of other LGAs' arrivals.
- Greying out small areas is display only; it does not change the model.

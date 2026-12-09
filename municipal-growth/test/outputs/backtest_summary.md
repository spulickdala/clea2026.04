# Housing pipeline and backtest: findings (phases 1 and 2)

Scripts: `test/housing_pipeline.R`, `test/housing_backtest.R`. Full check output: `pipeline_checks.txt`, `backtest_checks.txt`. Scores: `backtest_scores.csv`; LGA-level shares: `backtest_lga.csv`.

## Recommendation

**Go to phase 3, with a blend rather than a replacement.** Housing completions known in mid-2021 predicted where each SA4's 2021–25 growth went far better than momentum or size. The data favour a housing weight (α) of **0.75 to 1**. I suggest **α = 0.75** as a hedge. It costs about 0.5 pp of error against α = 1 and keeps some of the Hybrid pattern. Details are below. This needs your decision.

## Headline result (SA4, LGAs of 5,000+ people, June 2021 to June 2025)

Error is the population-weighted mean absolute error of LGA shares of SA4 growth, in percentage points (pp). Lower is better.

| Predictor | Error (pp) | Weighted correlation |
|---|---|---|
| A. Momentum (2016–21 growth share), as specified | 37.7 | 0.25 |
| A2. Momentum, robust version (see caveat 1) | 11.1 | 0.85 |
| B. Size (share of SA4 population) | 10.5 | 0.85 |
| **C. Pipeline, as known mid-2021** | **6.4** | **0.92** |
| D. Pipeline, full hindsight (upper bound) | 6.2 | 0.93 |
| Blend α = 0.25 / 0.5 / 0.75 (A2 with C) | 9.3 / 7.9 / 6.9 | 0.88 / 0.90 / 0.91 |

- C beats A in 63% of LGAs and beats the robust A2 in 58%.
- Resampling SA4s (1,000 draws): C is better than A2 by 4.6 pp, with a 90% interval of 2.7 to 6.7 pp, and was better in every draw.
- The best α was 1 in 91% of draws and 0.75 in 9%.
- The result holds in both sub-periods. For 2021–23 the errors are A2 11.1, C 7.5. For 2023–25 they are A2 11.3, C 6.1.
- By SA4 type, the pipeline helps most in capital cities (C 5.9 against A2 12.6; C beats A2 in 70% of LGAs). In the rest of state the gap is smaller (C 7.3 against A2 8.1; 51% of LGAs). The best α there is 0.75.
- Within GCCSAs (secondary result) the ranking is the same. Errors are smaller because the groups are bigger: C 1.8, D 1.5, B 2.8, A2 2.6, A 4.9.

## Caveats you should weigh

1. **Momentum as specified is unfair to Hybrid.** Where an SA4's 2016–21 growth was near zero or negative (inner Melbourne, inner Sydney, Darwin), LGA shares of that growth explode (for example 1,550% for the City of Melbourne). That inflates A's error to 38 pp. I kept A as specified and added A2 (negative growth floored at zero; falls back to size when SA4 growth was under 1% of population). **Use A2 as the fair comparison.** Also, Hybrid is not literally "share of 2016–21 ERP growth". It uses the Census migration matrix and is scaled to budget targets. I did not test Hybrid itself, so the real comparison with Hybrid is still open.
2. **Most of the predictive power is recent approvals, not the lag machinery.** A plain share of approvals in the 12 months to June 2021 (no lags or abandonment) scores 6.8 pp, close to C's 6.4. The pipeline adds only a small amount over approvals alone. This is good news for simplicity: the signal is robust to the lag and abandonment assumptions.
3. **The pipeline leans on a flat-approvals assumption.** Of FY22–25 completions in C, only 28% come from approvals actually observed by June 2021. The share resting on the assumption is 23% in FY22, 77% in FY23, 88% in FY24 and 99% in FY25. For FY22 alone (a 2021–22 test, where C is 77% observed pipeline) the pipeline still beats size, but momentum A2 is about as good (A2 13.6, C 14.8, approvals share 14.2 pp; best α 0.25 to 0.5). One year of ERP growth is noisy, so I would not lean on this result either way. For the same reason, 2021–25 may flatter housing: approvals to June 2021 were a COVID-era boom, and the flat assumption overstates FY22–25 completions in total (C 870,000 against 692,000 in D). This affects shares much less than levels.
4. **Size is a strong baseline.** B (10.5 pp) is as good as robust momentum. Part of housing's lead is simply that big LGAs get both more homes and more people. C still halves B's error.
5. **Building types.** Houses and townhouses alone score 9.2 pp and apartments alone 18.9 pp, so apartments carry real information in capital cities but not alone. I did not run residents-per-dwelling weights: the project holds no source for them and you asked me not to invent values. If you can supply them (or approve a Census-based source), I can add them.
6. **COVID period.** 2021–25 includes the migration swings and a rebound in inner cities, which hurts momentum. The 2023–25 window, less affected, gives the same ranking. A repeat on a quieter period is not possible with these approvals (they start July 2018).
7. **Data quality.**
   - ERP between Censuses is an ABS estimate.
   - 171 of 538 LGAs are under 5,000 people at June 2021 and are excluded. Shares are computed among the included LGAs only, so they sum to 1 within each SA4 but are not the full SA4 total.
   - SA4s with growth of 500 or fewer people are dropped (3 for 2021–25; 5 for 2021–23; 7 for 2023–25).
   - Six SA4s fall back to size for momentum A, and nine for A2 (growth too small).
   - Housing predictors never needed a fallback.
   - The `approx` flag affects only the stock-based validation in phase 1, not this ERP-based test.

## Phase 1: pipeline validation (FY2021 and FY2022)

- The pipeline is calibrated only by ABS averages. No fitting to stock.
- LGA-level correlation of expected completions with ABS dwelling stock change is **0.94 (FY21) and 0.96 (FY22)**, using the 320 non-approximate LGAs. Spearman is 0.97 and 0.96.
- Level: expected completions run above stock change by 8% in FY21 and 23% in FY22. Nationally that is 171,000 against 158,000 in FY21 and 192,000 against 147,000 in FY22.
- **Implied demolition and other gap, by state**

  | State | FY21 | FY22 |
  |---|---|---|
  | NSW | 2% | 24% |
  | VIC | −1% | 26% |
  | QLD | 17% | 6% |
  | SA | 26% | 32% |
  | WA | 31% | 45% |
  | TAS | −14% | 7% |
  | NT | 21% | 3% |
  | ACT | 2% | −1% |

  These are too large and too variable to be demolitions alone. They also reflect modelled stock estimates, pre-July-2018 approvals missing from FY21 (apartment coverage about 89%), and the ABS averages. I have not forced a fit.
- The weighted error is 25% (FY21) and 36% (FY22) of stock change. This is why I would use the pipeline for **shares**, not levels.

## Assumptions (all of them)

- **Approvals.** New dwellings, total sectors, detailed building-type codes only.
- **Abandonment.**
  - The ABS publishes the state rate for all building types together, and only for NSW, VIC, QLD, SA and WA.
  - For TAS, NT, ACT and the territories, I use the national rate by type (houses; other residential).
  - Townhouses and apartments use the "other residential" rate.
  - The rate is the one for the year of approval, although the ABS rate is for the year of abandonment.
- **Lags.** The ABS publishes apartment lags only for NSW, VIC and QLD, so other states use the national figure. Total lag = commencement time + completion time. FY2026 figures are partial-year.
- **Timing.** Completions spread with a triangular window of ±2 quarters around the rounded lag. This is an assumption, not an ABS distribution.
- **Predictor C.** Lag and abandonment parameters are held at FY2021 values, the latest year known in mid-2021, for all of its approvals.
- **Other.**
  - SA4 groups need at least two included LGAs.
  - Growth must exceed 500 people.
  - Weights are LGA ERP at June 2021.

## Checks

1. **Approvals.**
   - The detailed codes sum to the totals: 121+122 = 120, 131–134 = 130, and 110+120+130 = 100. There were zero mismatches in 54,264 LGA-months.
   - Private plus public equals the total in all 96 months.
   - State rows equal the sum of their LGAs exactly (Australia 1,509,304 dwellings).
   - Blank rows dropped: 2. No "np" values in new work.
   - National new houses: 6,704 to 10,438 a month in 2024–25 (October 2024 was 10,438), at or a little above the ABS range you gave (about 9,000 to 10,000).
   - Other work types are 0.95% of new dwellings, and are excluded.
2. **LGA codes.**
   - All 548 LGAs in the 2025 list are matched.
   - Recoded explicitly: Moreland 25250 to Merri-bek 24700 and East Arnhem 71300 to 71500 (8,154 dwellings recoded in total).
   - Unmapped: 112 dwellings (0.007%). Codes 14200 (56 dwellings) and 10130 (48) appear only in 2018–20 and are not in the correspondence, so I could not check their names. Code 59799 has 8 dwellings (offshore or migratory). The remaining codes are "no usual address" or "migratory" codes, with no dwellings.
   - Columns 4 and 5 of the correspondence sheet are misaligned, so I used code identity plus the two explicit recodes.
3. **Conservation.** Approvals of 1,509,192 = completed to June 2026 (1,215,788) + still in pipeline (258,925) + abandoned (34,479). The difference is 0.
4. **Backtest shares.** They sum to 1 within every group for the actual shares and every predictor (all periods, SA4 and GCCSA).

## Files

`pipeline_completions_lga.csv`, `pipeline_parameters.csv`, `backtest_scores.csv`, `backtest_lga.csv`, this summary, plus `*_checks.txt` and `*_run_log.txt`. The `.rds` caches are intermediate files. Nothing in `model/`, `forecasts/` or the dashboards was changed.

## Decision needed

Proceed to phase 3 (FY26–FY30 housing shares, blended with Hybrid), and with which α? The data support α between 0.75 and 1; I would use 0.75. Phase 3 will use the same flat-average assumption beyond the observed pipeline. Almost all of FY29–FY30 would rest on it, and I will report that share.

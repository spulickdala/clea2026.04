# Phase 3: housing-based shares of SA4 growth, FY26 to FY30 (α = 0.75)

Script: `test/housing_forecast_shares.R`. Output: `forecast_shares_lga.csv` (LGA × FY). Checks: `forecast_shares_checks.txt`. Nothing was written to the Excel model.

## Method

- **Hybrid.** Population by LGA from `forecasts/261110 … v4.xlsx` sheet 3G. v3 sheet 3.3 matches it exactly (548 LGAs, maximum difference 0).
- **Housing share.** Each LGA's share of its SA4's expected completions. Completions come from approvals to June 2026, plus a flat assumption beyond that: each LGA × type's average monthly approvals over the 12 months to June 2026 (`FLAT_MONTHS`, adjustable).
- **Blend.** 0.75 × housing share + 0.25 × Hybrid share, applied to the SA4's Hybrid growth. SA4 and GCCSA totals therefore equal Hybrid's.
- **Who takes part.** As in the backtest, only LGAs with ERP of at least 5,000 at June 2025 (369 of 548). Smaller LGAs keep Hybrid's growth.
- **Hybrid kept** in an SA4-year with fewer than two taking-part LGAs, Hybrid growth of 500 or fewer people, or no completions. In FY26, 11 LGAs (single-LGA SA4s) and 72 LGAs (low-growth SA4s) were kept this way. The rule column in the CSV shows each case.

## How much rests on the assumption

| FY | Expected completions (national) | Share resting on the flat assumption |
|---|---|---|
| 2026 | 184,455 | 0% |
| 2027 | 190,580 | 13% |
| 2028 | 194,032 | 71% |
| 2029 | 201,470 | 83% |
| 2030 | 201,840 | 99% |

FY28–30 shares are therefore essentially "recent approvals continue", not an observed pipeline. The backtest found this signal useful, but it was tested on one window (2021–25).

## Checks

- SA4 and GCCSA totals equal Hybrid's in every FY: maximum difference below 0.00000001 people.
- Blended shares sum to 1 in every blended SA4-year.
- No negative populations.
- Five SA4-years have an unstable Hybrid share (an LGA outside −25% to 125% of its SA4). They are flagged in `hybrid_share_unstable`.

## 20 LGAs that move most against Hybrid (end-FY30 population)

| LGA | State | SA4 | Hybrid growth FY26–30 | Blended growth | Change | % of FY30 pop |
|---|---|---|---|---|---|---|
| Camden | NSW | Sydney - South West | 35,777 | 23,773 | −12,004 | −6.6 |
| Wanneroo | WA | Perth - North West | 22,325 | 33,389 | 11,064 | 4.1 |
| Wyndham | Vic. | Melbourne - West | 55,585 | 46,225 | −9,360 | −2.3 |
| Fairfield | NSW | Sydney - South West | 1,211 | 9,291 | 8,080 | 3.8 |
| Melbourne | Vic. | Melbourne - Inner | −3,766 | 2,289 | 6,055 | 3.1 |
| Stirling | WA | Perth - North West | 20,135 | 14,160 | −5,975 | −2.2 |
| Joondalup | WA | Perth - North West | 11,078 | 5,988 | −5,089 | −2.7 |
| Wollondilly | NSW | Sydney - Outer West and Blue Mountains | 7,841 | 12,907 | 5,067 | 7.2 |
| Melton | Vic. | Melbourne - West | 41,806 | 46,198 | 4,392 | 1.6 |
| Bayside (NSW) | NSW | Sydney - City and Inner South | 12,613 | 8,329 | −4,284 | −2.1 |
| Sydney | NSW | Sydney - City and Inner South | 2,927 | 7,211 | 4,284 | 1.7 |
| Rockingham | WA | Perth - South West | 13,770 | 17,914 | 4,144 | 2.4 |
| Kingston (Vic.) | Vic. | Melbourne - Inner South | 11,760 | 7,820 | −3,940 | −2.2 |
| Yarra | Vic. | Melbourne - Inner | 6,692 | 2,767 | −3,925 | −3.6 |
| Liverpool | NSW | Sydney - South West | 21,244 | 25,169 | 3,924 | 1.4 |
| Inner West | NSW | Sydney - Inner West | 10,794 | 7,039 | −3,755 | −1.8 |
| Armadale | WA | Perth - South East | 14,940 | 18,639 | 3,699 | 2.9 |
| Melville | WA | Perth - South West | 10,017 | 6,342 | −3,675 | −2.9 |
| Bayswater | WA | Perth - North East | 8,099 | 4,436 | −3,664 | −4.3 |
| Swan | WA | Perth - North East | 23,749 | 27,114 | 3,365 | 1.6 |

In total about 141,000 people shift between LGAs within SA4s by FY30, and 143 LGAs move by more than 1% of their FY30 population.

## Things to look at before using it

- **Camden and Fairfield.** Hybrid gives Camden 65% of its SA4's growth and Fairfield about 0%, while completions give them 33% and 21%. The movements are large, so check them against known projects before relying on them.
- **Melbourne and Yarra.** Hybrid has the City of Melbourne shrinking, and housing pulls it up. This is the same inner-city pattern that made momentum unstable in the backtest.
- **Not tested.** The backtest tested housing against ERP growth shares, not against Hybrid's own forecasts. Hybrid is also scaled to GCCSA budget targets, which the blend does not touch.
- **Excel.** Nothing has been put into the model, as agreed. You decide.

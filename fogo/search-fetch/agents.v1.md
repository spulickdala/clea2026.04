# FOGO Rollout Tracker: Framework

## Goal
Know, for every Australian council, **whether and when it rolled out FOGO, or has announced it will**.

## Success looks like
- One row per council (~537), none missing
- Every row has a **status**, a **year**, and a **source link**
- Anything uncertain is flagged rather than guessed
- Someone else could re-check any row in under a minute

## Key questions the data must answer
1. Which councils have FOGO today?
2. What year did each one start?
3. Which have announced a future rollout, and for when?
4. Which have nothing planned?

## Definitions (locked in before collecting)

| Term | Meaning |
|---|---|
| **FOGO** | Food and garden organics collected together in one bin |
| **GO only** | Garden organics only (tracked separately, not counted as FOGO) |
| **Rolled out** | Service is live for residents |
| **Announced** | Council has publicly committed to a start date or year |
| **Trial** | Limited pilot, not the full service |
| **None found** | No evidence of FOGO or an announcement |
| **Coverage** | Whole council, partial (staged), or unknown |

## Data fields

| Field | Example |
|---|---|
| Council | City of X |
| State | WA |
| Status | Rolled out |
| Year started | 2021 |
| Year announced | 2019 |
| Planned start | n/a |
| Coverage | Whole council |
| Source link | URL |
| Date checked | 28 Nov 2026 |
| Confidence | High / Medium / Low |

## Process
1. **Check** for an existing dataset
2. **Build** the master council list (ABS)
3. **Bulk fill** from state agency lists
4. **Gap fill** council by council via web search
5. **Flag** low-confidence rows
6. **Spot-check** ~10% by hand
7. **Refresh** announced councils every 6 months

## Division of labour

| Claude | You |
|---|---|
| Searches, reads pages, fills rows | Approve the definitions |
| Logs sources and confidence | Spot-check a sample |
| Flags conflicts and gaps | Decide how to treat edge cases |

## Scope decisions for you
- **Coverage**: all of Australia, or start with one state?
- **Output**: spreadsheet only, or also a map or chart?
- **Purpose**: research, advocacy, or business use? (This changes how strict the accuracy needs to be.)

## Risks
- Council pages are inconsistent, so some years won't be findable
- Staged rollouts blur the "year started"
- Dates slip, so announced rollouts go stale
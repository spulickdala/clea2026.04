# FOGO Rollout Tracker: Framework (v2)

## Goal
Know, for every council in our list, **whether and when it rolled out FOGO, or has announced it will**.

## Success looks like
- One row per council in `lga_to_sa4.csv` (548 names), none missing, none added
- Every row has a **status**, a **year** (where applicable), and an **inspectable source link**
- Anything uncertain is flagged rather than guessed
- Someone else could re-check any row in under a minute (link + verbatim quote + archive link)

## Purpose (decided)
Research: build a **timeline** of FOGO adoption across Australian councils. What this means:
- **Dates matter most.** Year started, year announced and planned start are the core fields; a wrong year is worse than a blank.
- **Date precision is recorded** (day / month / year / unknown) so the timeline shows how exact each date is.
- **Events, not just snapshots.** Where sources show several milestones (announced, trial, rolled out, expanded), they go in a separate Events table with one line per milestone, each with its own source.
- **"Year started" is never inferred** from a document's publish date. It needs a source that states the start. Otherwise leave it blank and flag it.
- **Research-grade accuracy**: Low-confidence years are excluded from timeline charts by default but kept in the data.

## Key questions the data must answer
1. Which councils have FOGO today?
2. What year did each one start?
3. Which have announced a future rollout, and for when?
4. Which have nothing planned?

## Master list (locked)
- **Only** councils in `lga_to_sa4.csv` are in scope. No other list is used for membership.
- Names are used exactly as written in the file (e.g. "Bayside (NSW)").
- State is derived from the name suffix / SA4 name; unresolved ones are flagged.
- The 6 "Unincorporated ..." rows have no council and are excluded from sampling and searching.
- No state-level master lists exist. All data comes from per-council web searches.

## Definitions (locked before collecting)

| Term | Meaning |
|---|---|
| **FOGO** | Food and garden organics collected together in one bin |
| **GO only** | Garden organics only (tracked separately, not counted as FOGO) |
| **Rolled out** | Service is live for residents |
| **Announced** | Council has publicly committed to a start date or year |
| **Trial** | Limited pilot, not the full service |
| **None found** | No evidence of FOGO or an announcement after all search passes |
| **N/A – no council** | Unincorporated area |
| **Unknown** | Not yet checked |
| **Coverage** | Whole council, partial (staged), or unknown |

Status takes exactly one of: Rolled out, Announced, Trial, GO only, None found, N/A – no council, Unknown.

**Year started** = first year any residents received the service. Staging detail goes in Coverage and Notes.

## Edge cases
Recorded in the **Notes** field, not as separate statuses. Examples to capture there:
- Food scraps accepted in the garden bin
- Drop-off only vs kerbside
- Opt-in or paid service
- Houses covered but apartments not
- Staged rollout (which areas, which years)
- Conflicting sources

Rulings on how to *count* each case are still to be decided by the user.

## Data fields (one row per council)

| Group | Field | Notes |
|---|---|---|
| Identity | LGA name | Exactly as in the file |
| | State | Derived |
| | SA4 name, SA4 % overlap | From the file |
| Result | Status | One of the list above |
| | Year started | e.g. 2021 |
| | Year announced | |
| | Planned start | Year or date |
| | Date precision | Day / Month / Year / Unknown (applies to the dates above) |
| | Coverage | Whole / Partial / Unknown |
| | Events | Milestones live in the separate Events table (below) |
| Service detail | Bin lid colour | If stated |
| | Accepted materials | |
| | Collection frequency | |
| | Opt-in / paid | |
| Evidence | Primary source URL | Must be openable |
| | Source type | Council site / Minutes / News / Other |
| | Page title | |
| | Source date | Published or last updated |
| | Evidence quote | Verbatim, short |
| | Archive link | Wayback or similar |
| Backup | Secondary URLs | |
| | Search query used | |
| | Pass that found it | A / B / C / D |
| Quality | Confidence | High / Medium / Low |
| | Confidence reason | One line |
| | Conflict flag | Y/N |
| | Date checked | e.g. 30 Nov 2026 |
| Notes | Notes | Edge cases, free text |

## Events table (for the timeline)
One row per milestone, linked to the council row by LGA name.

| Field | Notes |
|---|---|
| LGA name | Key |
| Event type | Announced / Trial started / Rolled out / Expanded / Paused or ended |
| Event date | As precise as the source allows |
| Date precision | Day / Month / Year |
| Coverage affected | Which areas, if staged |
| Source URL, quote, archive link, source date | Same evidence rules as the main table |
| Confidence | High / Medium / Low |


**Confidence criteria**
- **High**: council's own page or council meeting papers
- **Medium**: news or a third party
- **Low**: inferred, old, or unconfirmed lead

**Conflict rule**: if sources disagree, the council's own page wins and the row is flagged.

## Process
1. **Build** the master council list from `lga_to_sa4.csv`
2. **Pilot**: ~20 councils across states; user reviews rows and queries (proposed)
3. **Search** per council, in passes (below)
4. **Flag** low-confidence and conflicting rows
5. **Spot-check** ~10% by hand, stratified by state and confidence, with Low and Medium sampled more heavily
6. **Refresh** announced councils every 6 months, and any whose planned year has passed

Run in state batches so work is resumable and each batch can be checked separately.

## Search passes (approved: A–D; E dropped)

| Pass | When | Query pattern |
|---|---|---|
| **A** Council site | Every council | `"{LGA}" council FOGO OR "food organics" OR "food and garden organics" bin` (variant: add `site:{council domain}`) |
| **B** Announcements | If A found no live service | `"{LGA}" council FOGO rollout 2027 OR 2028 OR "from July" "food and garden organics"` (variant: `"{LGA}" council minutes FOGO`) |
| **C** Start year | If rolled out but year missing | `"{LGA}" council "FOGO" launch OR "commences" OR "new service" residents` |
| **D** Confirm none | If still nothing | `"{LGA}" council green bin what goes in food scraps` and `"{LGA}" waste collection services bins` |
| **E** Regional leads (optional) | Sparse states only | `FOGO councils {state} rollout progress` (leads only, rated Low until a council page confirms) |

Estimated volume: roughly 1,100 to 1,600 searches.

## Division of labour

| Claude | You |
|---|---|
| Runs searches, reads pages, fills rows | Approve definitions and query set |
| Logs sources, quotes, confidence | Rule on edge-case counting |
| Flags conflicts and gaps | Spot-check a sample |

## Open decisions
- [x] Query set: **A–D** (E dropped)
- [x] Unincorporated areas (6 rows) are ignored/excluded
- [x] Pilot: 20 councils, seeded, stratified by state (see R/config.R)
- [ ] Edge-case counting rulings
- [x] Output: spreadsheet only (output/fogo_pilot.xlsx)
- [x] Purpose: **research, to build a timeline** (see Purpose section)

## Risks
- Council pages are inconsistent, so some years won't be findable
- Staged rollouts blur the "year started"
- Dates slip, so announced rollouts go stale
- Council pages change or disappear, hence the archive link
- Search results can surface the wrong council when names repeat, hence the state-suffixed names

## Pilot workflow (R, run from this folder)
1. `Rscript R/01_select_pilot.R`  -> data/pilot_councils.csv (seeded sample; edit R/config.R to change size/seed/forced councils)
2. `Rscript R/02_make_queries.R`  -> data/queries.csv (edit query templates in this script)
3. Searching and page reading is done by Claude; findings are written to data/results.csv and data/events.csv (plain CSV, editable by hand)
4. `Rscript R/03_build_workbook.R` -> output/fogo_pilot.xlsx (validates rows, writes Councils / Events / Queries / Checks sheets)
Requires R packages: readr, dplyr, stringr, tidyr, openxlsx.

## Pilot lessons (30 Nov 2026)
- Search returns links only; the evidence comes from fetching the council page, so each council needs search + fetch.
- Small rural councils often return only state-wide noise; their own waste page may not be found. Those rows are Low confidence and need a manual look.
- Start years are often missing from council pages; the timeline will have gaps unless news or minutes are searched (pass C needs strengthening).
- Quotes come from an automated page reader and may be lightly paraphrased; verify before relying on them.

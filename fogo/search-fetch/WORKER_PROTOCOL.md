# Worker protocol: FOGO council batch

You are given ONE batch: `data/batches/todo/<batch_id>.csv` (councils) and
`data/batches/queries/<batch_id>_queries.csv` (query templates already filled in).
Write exactly two files:
- `data/batches/done/<batch_id>_results.csv`  (one row per council in the batch, none missing)
- `data/batches/done/<batch_id>_events.csv`   (one row per dated milestone; may be header-only)

Columns, order and allowed values are fixed in `R/config.R` (`results_cols`, `events_cols`, `allowed_*`).
Do not add, rename or reorder columns. Use plain CSV, every field double-quoted, internal double quotes doubled.
Leave a field blank rather than guessing. Dates: `YYYY`, `YYYY-MM` or `YYYY-MM-DD`.

## Steps per council (stop as soon as the question is answered)
1. **Pass 0** (once): search for the council's official website; record `council_domain`.
2. **Pass A**: search the A query. From the results, FETCH the best council-owned page (council domain, `.gov.au`). If A returns nothing council-specific, run **A2** (`site:{domain}`).
3. Read the fetched page. If a service is live, extract: lid colour, accepted materials, frequency, opt-in/paid, coverage, any start date.
4. **Pass C / C2 / C3** only if live service but start year missing. Look for a council media release, minutes or local news that STATES the start. Fetch it.
5. **Pass B / B2 / B3** only if no live service found. Look for a dated commitment (strategy, minutes, media release) giving a start year.
6. **Pass D / D2** only if still nothing: look for the council's bin guide to confirm none / GO only.
7. Budget: at most 8 searches and 6 fetches per council. If exhausted, record what you have; use Low confidence or Unknown.

## Evidence rules (non-negotiable)
- Primary URL must be a page you actually FETCHED and read. `evidence_method` = `Page fetched`. If you only saw it in a search result, `Search result only` (max confidence Medium, usually Low). If nothing, `Not found`.
- Do not use state agency pages, grant pages or news about other councils as the primary source for a council. Put them in `secondary_urls` as leads only.
- `evidence_quote`: a SHORT phrase copied from the fetched page that supports the status (under 300 characters). Never write a quote you did not see. The page reader can paraphrase: for any quote that matters (a start date, a status), re-fetch with a prompt asking for the exact wording, or note 'close paraphrase' in `notes`.
- `year_started` = first year any residents got the service, and only if a source STATES it. Never infer it from a page's publish date unless the page says the service started in that period (record the basis in `confidence_reason`). Blank if unknown.
- Vague or financial-year future dates (e.g. '2027/2028', '2027-28', 'by 2030'): put the EARLIEST calendar year in `planned_start`, keep the original wording in `notes`, and lower confidence to Medium at most.
- A page that describes a start date that is now in the past in future tense (e.g. 'will start 1 July 2026' when today is after that): treat the date as the planned start, status `Rolled out` only if another source confirms it is live; otherwise `Announced` with `[STALE]`.
- `year_announced` = year the council publicly committed. `planned_start` = year or date of an announced future start.
- Same-name councils: confirm the page is for the right council and state (see `state` column).
- Pages that fail to load, need sign-in or are blocked: say so in `notes`; do not work around blocks.
- Page date: put the page's published/updated date in `source_date` if shown, else `not shown`.

## Status
Exactly one of: `Rolled out`, `Announced`, `Trial`, `GO only`, `None found`, `Unknown`. (`N/A - no council` exists in the config but is only for unincorporated areas, which are never in a batch; do not use it.)
- `Rolled out`: live FOGO (food + garden in one bin). `GO only`: garden organics only (food scraps excluded).
- `Announced`: a council-stated start year/date for the future. A mere strategy aspiration or "exploring viability" is NOT Announced (use `None found` and say so in notes).
- Opt-in or paid live FOGO bins: record the status that matches the service (usually `Rolled out`), tag `[OPT-IN]` or `[PAID]`, and explain in notes. The project owner has not yet ruled on how these count, so do not drop them.
- A service that was paused, ended or replaced (e.g. food organics stopped, garden organics only now): status reflects what is live today; record the history as events and tag `[CONFLICT]` if sources disagree.
- `Trial`: limited pilot only. `None found`: evidence checked, no FOGO or commitment. `Unknown`: could not get evidence either way (page won't load etc.).

## Confidence
- **High**: council's own page / minutes / media release, fetched, explicitly states the status (and the year, if given). Dated source.
  - DEEP-DIVE RULE (2026-12): a dated council newsletter/e-news (source_type `Newsletter`) or a dated article from a reputable local news outlet (source_type `News`) that EXPLICITLY states the fact (e.g. "FOGO bins were rolled out in March 2021") may also be High, provided the page was fetched, the quote is verbatim, `source_date` is filled and nothing else conflicts. Undated, vague ("recently"), pre-launch or future-tense articles stay Medium. Always name the outlet in notes.
- **Medium**: council page with a gap (e.g. no start year), or a news report, or an undated source.
- **Low**: nothing found, thin pages, or absence-of-evidence only. Always write `confidence_reason`.

## Edge cases (record in `notes`, tag at the start)
`[STAGED]` rollout in phases/areas; `[PARTIAL]` not all households; `[OPT-IN]` or `[PAID]`; `[DROP-OFF]` depot only; `[FOOD-IN-GO-BIN]` food scraps accepted in garden bin without being called FOGO; `[APARTMENTS]` MUDs excluded; `[TRIAL-ONLY]`; `[STALE]` source looks old; `[CONFLICT]` sources disagree (also set `conflict_flag` = Y; the council's own page wins); `[EXPLORING]` viability study only.

## Events
One row per dated milestone with its own source URL (fetched). Types: `Announced`, `Trial started`, `Rolled out`, `Expanded`, `Paused or ended`. Put planned future milestones as `Announced` with the planned date and say "planned" in notes.

## Finish
1. Run `Rscript R/07_check_batch.R <batch_id>` (the batch id is the only argument, no trailing characters) until it prints `OK: no errors.`
2. Check the two files have the right headers and one results row per council.
3. Reply with 5 lines max: counts by status, councils left Unknown/Low, any page that was blocked.

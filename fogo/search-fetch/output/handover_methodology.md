# FOGO rollout tracker: methodology handover

You are taking over web search and extraction for a research project. Read this whole note first. Follow it exactly; where it says "leave blank", leave blank.

## 1. What the project is
We are building a timeline of when Australian councils moved to **FOGO** (Food Organics and Garden Organics: one green-lid bin taking food scraps and garden waste). The audience is a research team, so **an honest blank beats a guess**.

Scope: the 542 councils in `lga_to_sa4.csv` (6 unincorporated areas are excluded). Use only councils in that list. Same-name councils exist across states, so always check the `state` column and confirm the page is for the right council.

Premise being tested: when a council moves from a 2-bin system (rubbish + recycling) or a 2-bin + garden organics (GO) system to FOGO, the share of waste in the green bin rises and landfill falls.

## 2. The columns that matter
The human-edited workbook `output/fogo_all.xlsx` is the **source of truth** for `status`, `year_started` and `planned_start`. Never overwrite those. If your evidence disagrees, record it in `notes` with the tag `[CONFLICT]` and leave the value alone.

| Column | Meaning |
|---|---|
| status | `Rolled out`, `Announced`, `Trial`, `GO only`, `None found`, `N/A - no council` |
| year_started | First year any residents got the service, **only if a source states it** |
| year_announced | Year the council publicly committed |
| planned_start | Council-stated future start (year or date) |
| previous_state | What the council had before FOGO: `2-bin`, `GO + 2-bin`, or `Unknown` |
| previous_state_evidence | Where that came from |
| opt_in_or_paid, coverage | Only meaningful where there is a FOGO service or plan |
| confidence, confidence_reason | See section 5 |
| primary_url, source_type, source_date, evidence_quote, secondary_urls, notes | Evidence trail |

Dates in the workbook are **financial years** (July to June), labelled `FY27-28`. A bare year Y means the FY starting that year (2027 = FY27-28). A dated month goes into the FY it falls in (2027-03 = FY26-27; 2027-07 = FY27-28). Do the conversion when you write; keep the original wording in `notes`.

## 3. Definitions of status
- **Rolled out**: live FOGO (food + garden in one bin).
- **GO only**: garden organics only; food scraps excluded.
- **Announced**: the council itself states a future start year or date. A strategy aspiration or "exploring viability" is NOT Announced; use `None found` and say so in `notes`.
- **Trial**: limited pilot only.
- **None found**: evidence was checked and there is no FOGO or commitment.
- Opt-in or paid FOGO bins: record the status matching the service, tag `[OPT-IN]` or `[PAID]`, and explain in `notes`. The project owner has not ruled on how these count, so do not drop them.
- A service that was paused or replaced: status is what is live **today**; record history in `notes`.

## 4. Search procedure per council (stop as soon as the question is answered)
1. Find the council's official website (council domain or `.gov.au`). Record the domain.
2. Search: `"<council>" council FOGO food organics garden organics bin start date`. **Fetch** the best council-owned page.
3. If a service is live: note lid colour, accepted materials, frequency, opt-in/paid, coverage, and any start date.
4. If live but no start year: look for a council media release, minutes, newsletter or local news article that **states** the start. Fetch it.
5. If no live service: look for a dated commitment (strategy, minutes, media release) giving a start year.
6. If still nothing: look for the council's bin guide to confirm none or GO only.
7. **Budget: at most 8 searches and 6 fetches per council.** If exhausted, record what you have with Low confidence.

## 5. Evidence rules (non-negotiable)
- `primary_url` must be a page you actually **fetched and read**. If you only saw it in search results, say so and cap confidence at Medium (usually Low).
- Do not use a state agency page, a grant page, or news about another council as the primary source. Put those in `secondary_urls` as leads only.
- `evidence_quote`: a short phrase (under 300 characters) copied from the fetched page. **Never write a quote you did not see.** Page readers paraphrase; for any quote that matters (a start date, a status), re-fetch with a prompt asking for the exact wording, or write "close paraphrase" in `notes`.
- **Never infer `year_started` from a page's publish date.** Only use a year the source says.
- Future-tense text about a date that has passed ("will start 1 July 2026" read after that date) is a planned start, not proof of rollout. Mark `Announced` with `[STALE]` unless another source confirms it is live.
- Pages that fail, need a sign-in or are blocked: say so in `notes`. Do not work around blocks.
- Put the page's published or updated date in `source_date`, or `not shown`.

**Confidence**
- **High**: a council page, minutes or media release, fetched, explicitly stating the status (and year if given), with a verbatim quote. A dated council newsletter or a dated article from a reputable local outlet that explicitly states the fact may also be High if the quote is verbatim, `source_date` is filled and nothing conflicts. Name the outlet in `notes`.
- **Medium**: a council page with a gap (no start year), a news report, or an undated source.
- **Low**: thin pages, nothing found, or absence of evidence only. Always fill `confidence_reason`.

**Tags** at the start of `notes`: `[STAGED]` phased rollout; `[PARTIAL]` not all households; `[OPT-IN]` / `[PAID]`; `[DROP-OFF]` depot only; `[FOOD-IN-GO-BIN]` food scraps accepted in the garden bin without being called FOGO; `[APARTMENTS]` units excluded; `[TRIAL-ONLY]`; `[STALE]`; `[CONFLICT]` sources disagree (the council's own page wins); `[EXPLORING]` viability study only.

## 6. The previous_state task
For every council with a FOGO service or plan (Rolled out, Announced, Trial), find what it collected **before** FOGO:
- `2-bin`: rubbish + recycling only, no organics bin.
- `GO + 2-bin`: a garden organics (green waste) bin existed first, then food scraps were added.
- `Unknown`: no source says. Do not guess from the council's size or location.
Useful wording: "third bin", "new green-lid bin" (suggests 2-bin before); "existing green bin", "food scraps can now be added", "upgrade" (suggests GO + 2-bin). A "three-bin" system can be GO already, so read the sentence. Always fill `previous_state_evidence` with a short quote and the source. For councils with status `GO only` the previous state is `GO + 2-bin`; for `None found` it is `2-bin` (set already).

## 7. What went wrong before (avoid these)
- **Fetch rate limits.** Six or seven parallel workers hit an hourly page-fetch limit and stalled. Run **3 to 4 workers at a time**; if you hit a limit, pause about an hour.
- **Batch size.** About 8 councils per worker with the budgets above worked. Larger batches ran out of steps.
- **Year guessing.** Early runs inferred start years from publish dates. This is the most common error. Do not do it.
- **Paraphrased quotes** passed off as exact. Verify before recording.
- **Same-name councils** (for example Bayside, Campbelltown, Central Coast) matched to the wrong state.
- **Perth/Peel metro councils** often show None found or GO only; check these twice, because many have rolled out.

## 8. Cross-checks and review
- NSW: compare against the NSW EPA FOGO services list.
- A second, manually curated source exists as markdown files in `./markdown` (search it with regex and read only matching sections; **never open whole files**, they are huge). `R/13_markdown_extract.R` already extracts date and previous-state signals from it.
- Anything that conflicts with the workbook is flagged, never overwritten.

## 9. Output format
One CSV row per council, one per batch, every field double-quoted, columns exactly as in the workbook. Leave a field blank rather than guess. At the end of each batch reply in five lines or fewer: counts by status, councils left Unknown or Low, and any blocked pages.

## 10. Tips for a cheaper model
- Work one council at a time; do not carry assumptions from one council to the next.
- Prefer the council's own site. Treat everything else as a lead.
- If you are unsure, the correct answer is `Unknown` / blank with Low confidence and a clear `confidence_reason`. A confident wrong answer costs far more than a blank.
- Re-read section 5 before writing each row.

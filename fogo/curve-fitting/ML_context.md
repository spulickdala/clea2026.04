# Task: predict council bin systems and waste proportions (R)

Write **one R script** that does two modelling tasks on Australian council data and saves the filled-in data to **one CSV file**.

## Input
`latest_FOGO_with_lga_census.csv`, one row per council. Columns:
- **Identifiers:** `Council`, `State`, `lga_code`, `lga_name_2021`.
- **Bin system:** `Previous bin type` = `2-bin`, `GO + 2-bin` or `Unknown` (the system *before* any FOGO rollout).
- **FOGO timing:** `Past rollout (FY)`, `Announced rollout (FY)`, `Latest stable waste year`. Values look like `FY15-16`; read that as ending in 2016. `By FY06-07` means "by 2007". Blank rollout = **assume no FOGO system**.
- **Targets for task B:** `Dry recycling / yellow bin (%)`, `Residual / red bin (%)`, `Organics / green bin (%)`. These are strings like `18.6%` and sum to 100. Some councils have none (blank).
- **Census predictors (already % where possible):** `log10_pop`, `log10_pop_density`, `pct_separate_house`, `pct_unoccupied_dwellings`, `pct_rented`, `median_household_income_pw`, `median_age`, `average_household_size`, `pct_indigenous`, `pct_industry_agriculture_forestry_fishing`, `pct_industry_mining`, `pct_industry_accommodation_food`, `pct_commute_public_transport`.

## Task A: classify the previous bin type
- **Train** on councils labelled `2-bin` or `GO + 2-bin`. **Predict** the `Unknown` ones.
- Use a **small decision tree** (`rpart`, shallow, e.g. maxdepth 3-4 with a sensible minbucket).
- **Features:** `State` plus the census predictors. Do **not** use the waste percentages or rollout dates as features.
- Work with the **probability** of each class, not just a label. Treat predictions below 0.65 confidence as uncertain. The probabilities are also needed as inputs to task B.

## Task B: predict the three bin percentages
- Targets: yellow, red, green. **Predict** for councils with blank percentages. **Train** on councils that have them.
- Use **kNN regression on the regressor vector**: average the neighbours' three percentages, weighted by inverse distance. Averaging keeps the total at 100, so check that.
- **Regressor vector:**
  - The bin system: known type, or the task A probabilities for `Unknown`.
  - `fogo_in_place` (rollout year <= latest stable year) and years since rollout.
  - `State` and the census predictors.
- **Scale** all numeric regressors using training-set means and SDs. Use a mixed distance (Gower) or a big penalty for a different state or system. Impute missing census values with the training median.
- **Councils with a blank rollout have no FOGO**, so they may only borrow neighbours that also have no FOGO.
- Choose **k by cross-validation**.
- For `Unknown` councils, blend the neighbour averages from each system, weighted by the task A probabilities.
- Also work out the **mean neighbour distance** for each prediction. Predictions whose distance is in the top 10% are `far_from_data`. (The min and max of the neighbours' values are not saved, because the output has no columns for them.)

## Validation (required)
- **Hold out whole states** (leave-one-state-out) and also run 10-fold CV.
- **Do feature selection inside the CV loops**, never on the full data.
- **Baseline to beat:** the median by state and system.
- **Metrics:** balanced accuracy for A; mean absolute error in percentage points per bin for B.
- If a model does not beat its baseline, **say so plainly**, recommend the baseline instead, and use the baseline to fill the output file for that task.

## Output: ONE file only
Save a single file, `latest_FOGO_with_lga_census_filled.csv`.
- **Same format as the input:** the same columns, in the same order, with the same rows in the same order. **No extra columns** (no `source`, no probabilities, no min/max ranges, no flags) and no other output files.
- **Task A fills `Previous bin type`.** Replace `Unknown` with the predicted type only when the confidence is 0.65 or more. If it is below 0.65, leave it as `Unknown`.
- **Task B fills the three percentage columns** for councils where they are blank. Write them in the input's format (strings like `18.6%`, 1 decimal place). Round so the three values sum to exactly 100.0%.
- **Never overwrite observed data.** Every cell that was filled in the input must come out identical. Only blank cells and `Unknown` bin types may change.
- Because the file has no flag columns, print the lists of `uncertain` councils (task A) and `far_from_data` councils (task B) in the console instead.
- Print a short summary of CV results and the tree's rules.

## Coding rules
- **Packages:** You may use any R packages, including ML libraries (e.g. `rpart`, `kknn`, `ranger`, `xgboost`, `glmnet`, `caret`, `tidymodels`) and data helpers (e.g. `dplyr`, `readr`). Use them where they make the code shorter, faster or more reliable.
- Keep `rpart` for task A and kNN for task B as the required models. You may also try another model as a challenger, but only if it goes through the same CV and is compared with the baseline.
- Put all `library()` calls in one block at the top. Add a small check that installs any missing package first (`if (!requireNamespace(pkg, quietly = TRUE)) install.packages(pkg)`).
- Script must run **line by line in the console**, with no command-line arguments. Use `setwd()` and relative paths, and `set.seed(2026)`.
- Short helper functions, clear comments, and a quick check (dimensions, missing counts, sums to 100) after each section. Finish with a check that the output has the same columns and rows as the input and that no observed value changed.
- Explain each step in one line. Do not add extras that weren't asked for.
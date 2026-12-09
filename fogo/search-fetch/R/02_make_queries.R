# 02_make_queries.R -- build search queries (passes 0, A-D) for a list of councils.
# Usage: Rscript R/02_make_queries.R [input.csv] [output.csv]
#   default: data/pilot_councils.csv -> data/queries.csv
# Edit the templates below to change wording. {LGA} = council name without "(NSW)" suffix,
# {STATE} = state code, {DOMAIN} = council web domain (filled by the worker after pass 0).
source("R/config.R")

templates <- tibble::tribble(
  ~pass, ~when, ~template,
  "0",  "first, once per council: find the official website",
        '{LGA} council {STATE} official website waste and recycling',
  "A",  "every council",
        '"{LGA}" council {STATE} FOGO OR "food organics" OR "food and garden organics" bin',
  "A2", "once the domain is known (use if A returns nothing council-specific)",
        'site:{DOMAIN} FOGO OR "food organics" OR "food and garden organics" OR "green bin"',
  "B",  "if A finds no live service",
        '"{LGA}" council {STATE} FOGO rollout 2027 OR 2028 OR "from July" "food and garden organics"',
  "B2", "if A finds no live service",
        '"{LGA}" council {STATE} minutes FOGO',
  "B3", "if A finds no live service",
        '"{LGA}" council {STATE} waste strategy FOGO "by 2027" OR "by 2028" OR "by 2030"',
  "C",  "if rolled out but start year missing",
        '"{LGA}" council {STATE} "FOGO" launch OR commences OR "new service" residents',
  "C2", "if rolled out but start year missing",
        '"{LGA}" council {STATE} FOGO bin rollout kerbside 2020 OR 2021 OR 2022 OR 2023 OR 2024 OR 2025',
  "C3", "if rolled out but start year missing (local news / minutes)",
        '"{LGA}" {STATE} council meeting organics kerbside service commence FOGO green bin food scraps',
  "D",  "if still nothing: confirm none / GO only",
        '"{LGA}" council {STATE} green bin what goes in food scraps',
  "D2", "if still nothing: confirm none / GO only",
        '"{LGA}" council {STATE} waste collection services bins'
)

clean_name <- function(x) str_trim(str_remove(x, "\\s*\\((NSW|Vic|Qld|WA|SA|Tas|NT|ACT)\\)$"))

args <- commandArgs(trailingOnly = TRUE)
in_path  <- if (length(args) >= 1) args[1] else path_pilot
out_path <- if (length(args) >= 2) args[2] else path_queries

councils <- read_csv(in_path, show_col_types = FALSE)

q <- tidyr::crossing(councils |> select(lga, state), templates) |>
  rowwise() |>
  mutate(query = template |>
           str_replace_all("\\{LGA\\}", clean_name(lga)) |>
           str_replace_all("\\{STATE\\}", state)) |>
  ungroup() |>
  select(lga, state, pass, when, query) |>
  arrange(lga, factor(pass, templates$pass))

dir.create(dirname(out_path), showWarnings = FALSE, recursive = TRUE)
write_csv(q, out_path)
message("Wrote ", nrow(q), " queries for ", nrow(councils), " councils to ", out_path)

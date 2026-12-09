# 01_select_pilot.R -- stratified, seeded sample of councils for the pilot.
# Output: data/pilot_councils.csv
source("R/config.R")

m <- load_master()

unres <- filter(m, state == "UNRESOLVED")
if (nrow(unres) > 0) {
  message("UNRESOLVED state for: ", paste(unres$lga, collapse = "; "))
  message("Add the SA4 names to `sa4_state` in R/config.R")
}

message("Master list: ", nrow(m), " rows; unincorporated (skipped): ", sum(m$unincorporated))
print(count(filter(m, !unincorporated), state))

pool <- filter(m, !unincorporated, state != "UNRESOLVED")
set.seed(pilot_seed)

picked <- lapply(names(pilot_alloc), function(s) {
  p <- filter(pool, state == s)
  slice_sample(p, n = min(pilot_alloc[[s]], nrow(p)))
}) |> bind_rows()

if (length(pilot_force) > 0) {
  extra <- filter(pool, lga %in% pilot_force, !(lga %in% picked$lga))
  picked <- bind_rows(picked, extra)
}

picked <- arrange(picked, state, lga)
write_csv(picked, path_pilot)
message("Wrote ", nrow(picked), " pilot councils to ", path_pilot)
print(picked, n = Inf)

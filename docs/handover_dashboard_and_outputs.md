# Handover: dashboard layout and how I like outputs presented

## Dashboard layout

- **Left sidebar = controls.** Geographic aggregation (State up to LGA), forecasting method, year, what the map shows (annual growth vs growth since the base year), zoom-to-state, area for the chart, CSV download.
- **Top row, two cards:** the map (left) and a population-by-method line chart (right).
- **Bottom, full width:** a scrollable table of the same selection. The CSV download matches it.
- **Hover** on the map gives a pop-up: area name and level, population, growth, and a rough split of growth into its drivers (with a muted note on what the split excludes). Greyed-out areas say why.
- Keep it simple: no extra pages, tabs or settings the user didn't ask for.

## How I like outputs

- **Static maps/charts are for slides.** Transparent background, no titles or headers (the slide supplies them), Public Sans font.
- **Colours are mine.** I give a list of hex codes. An odd count means diverging around zero, an even count means sequential. Don't pick your own palette.
- **One shared colour scale** across the national map and every zoom-in, so the same colour always means the same magnitude. Set the scale from the whole country, not the zoomed selection.
- **Zoom-ins** show the selected area in colour and its neighbours in light grey (outside the scale and legend), with smooth boundaries. An optional single outline marks the outer edge of the selection.
- **Legend is separate:** a horizontal gradient bar, exported on its own as a transparent PNG and matching the map exactly. Optional percentage labels on areas.
- **Everything is a setting at the top of the script,** run in the R console: no command-line flags, no importable functions. Reruns should be fast (cache heavy data).
- **Files:** scripts in the folder for their purpose, outputs in `maps/output/`, old versions in `archive/`. Never edit the source workbooks.
- **Working style:** short answers, say plainly what was tested and what wasn't, ask before big or hard-to-undo moves, and don't add features I haven't asked for.

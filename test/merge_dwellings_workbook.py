"""Merge the ABS building approvals CSVs and their metadata into one workbook.

Run from the project folder:  python3 test/merge_dwellings_workbook.py
Output: data/dwellings/lga_building_approvals_all_years.xlsx
  README    what is in the workbook
  Metadata  the eight 'LGA metadata YYYY-YY.xlsx' codebooks, stacked (one row per original row, with a year column)
  2018-19 ... 2025-26   one sheet per financial year (a single sheet cannot hold ~6 million rows: Excel's limit is 1,048,576)
Columns are put in one standard order in every sheet (the source files differ in order and in the case of lga_code).
Values are unchanged; 'np' (not published) stays as text. Fully blank rows are dropped.
"""
import csv, glob, os, re
import openpyxl, xlsxwriter

D = "data/dwellings"
OUT = os.path.join(D, "lga_building_approvals_all_years.xlsx")
COLS = ["app_month", "own_sector", "type_work", "type_bld", "lga_code", "dwl", "val"]
INT_COLS = {"own_sector", "type_work", "type_bld", "lga_code"}
files = sorted(glob.glob(os.path.join(D, "lga_*_formatted.csv")))
label = lambda f: re.search(r"lga_(\d\d)(\d\d)_", f).group(1).join(["20", ""]) + "-" + re.search(r"lga_(\d\d)(\d\d)_", f).group(2)

wb = xlsxwriter.Workbook(OUT, {"constant_memory": True, "strings_to_numbers": False})
bold = wb.add_format({"bold": True}); wrap = wb.add_format({"text_wrap": True, "valign": "top"})
readme = wb.add_worksheet("README"); meta = wb.add_worksheet("Metadata")

# ---- Metadata (stacked) ----
meta.write_row(0, 0, ["year", "source_file", "row_in_source", "item_or_code", "description"], bold)
r = 1
for f in sorted(glob.glob(os.path.join(D, "LGA metadata *.xlsx"))):
    year = re.search(r"(\d{4}-\d{2})", f).group(1)
    ws = openpyxl.load_workbook(f, read_only=True, data_only=True).worksheets[0]
    for i, row in enumerate(ws.iter_rows(values_only=True), start=1):
        a, b = (list(row) + [None, None])[:2]
        if a is None and b is None: continue
        meta.write_row(r, 0, [year, os.path.basename(f), i, a, b]); r += 1
meta_rows = r - 1

# ---- Data sheets ----
summary = []
for f in files:
    name = label(f)
    ws = wb.add_worksheet(name)
    with open(f, newline="", encoding="utf-8-sig") as fh:
        rd = csv.reader(fh); hdr = [h.strip().lower() for h in next(rd)]
        assert sorted(hdr) == sorted(COLS), (f, hdr)
        idx = [hdr.index(c) for c in COLS]
        ws.write_row(0, 0, COLS, bold); n = 0; blank = 0
        for row in rd:
            if not any(x.strip() for x in row): blank += 1; continue
            out = []
            for c, j in zip(COLS, idx):
                v = row[j].strip() if j < len(row) else ""
                if v == "": out.append(None); continue
                if c == "app_month": out.append(v); continue
                try: out.append(int(v) if c in INT_COLS or re.fullmatch(r"-?\d+", v) else float(v))
                except ValueError: out.append(v)   # e.g. 'np'
            n += 1; ws.write_row(n, 0, out)
    ws.freeze_panes(1, 0); ws.autofilter(0, 0, n, len(COLS) - 1)
    summary.append((name, os.path.basename(f), n, blank)); print(name, n, "rows;", blank, "blank rows dropped", flush=True)

lines = ["ABS Building Approvals by LGA, merged workbook", "",
         "Sheets: Metadata (all eight codebooks stacked) and one data sheet per financial year.",
         "Why not one data sheet: the data have about 6.1 million rows; Excel's limit is 1,048,576 per sheet.",
         "Columns (same order in every sheet): " + ", ".join(COLS) + ".",
         "Source files differ in column order and in the case of lga_code; they are standardised here. Values are unchanged; 'np' = not published (text).", "",
         "Sheet | source file | data rows | blank rows dropped"]
lines += [f"{a} | {b} | {c:,} | {d}" for a, b, c, d in summary]
lines += ["", f"Metadata sheet: {meta_rows} rows from {len(glob.glob(os.path.join(D, 'LGA metadata *.xlsx')))} files."]
for i, t in enumerate(lines): readme.write(i, 0, t)
readme.set_column(0, 0, 110)
wb.close(); print("Wrote", OUT)

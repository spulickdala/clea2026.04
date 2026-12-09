import geopandas as gpd

lga = gpd.read_file("data/shapefiles/LGA_2026_AUST_SHP_GDA2020/LGA_2026_AUST_GDA2020.shp")
sa4 = gpd.read_file("data/shapefiles/SA4_2026_AUST_SHP_GDA2020/SA4_2026_AUST_GDA2020.shp")

# Drop non-spatial rows (e.g. "No usual address", "Migratory") and use an equal-area projection
lga = lga[lga.geometry.notna()].to_crs(3577)[["LGA_NAME26", "geometry"]]
sa4 = sa4[sa4.geometry.notna()].to_crs(3577)[["SA4_NAME26", "geometry"]]

lga["lga_area"] = lga.area

# Intersect, then keep the SA4 with the largest overlap for each LGA
parts = gpd.overlay(lga, sa4, how="intersection", keep_geom_type=True)
parts["pct_overlap"] = parts.area / parts["lga_area"] * 100
best = parts.sort_values("pct_overlap", ascending=False).drop_duplicates("LGA_NAME26")

out = best[["LGA_NAME26", "SA4_NAME26", "pct_overlap"]].sort_values("LGA_NAME26")
out.columns = ["LGA name", "SA4 name", "% overlap"]
out["% overlap"] = out["% overlap"].round(1)
out.to_csv("data/lga_to_sa4.csv", index=False)
print(out)

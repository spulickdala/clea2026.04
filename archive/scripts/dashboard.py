import geopandas as gpd
import pandas as pd
import plotly.express as px
import streamlit as st

YEARS = ["2024-25", "2025-26", "2026-27", "2027-28", "2028-29", "2029-30"]
LEVELS = {"State": "State", "Cleanaway region": "Cleanaway Region", "SA4": "SA4", "LGA": "LGA"}


@st.cache_data
def load(level):
    pop = pd.read_csv("archive/workbooks/20261027 CLEA2026.04 - Muni Growth Benchmarks.csv", encoding="utf-8-sig",
                      usecols=["LGA", *YEARS, "SA4", "Cleanaway Region"]).dropna(subset=["LGA"])
    pop["2024-25"] = pop["2024-25"].str.rstrip("%").astype(float) / 100  # stored as e.g. "5953800.00%"
    lga = gpd.read_file("data/shapefiles/LGA_2026_AUST_SHP_GDA2020/LGA_2026_AUST_GDA2020.shp")
    lga = lga[lga.geometry.notna()].rename(columns={"LGA_NAME26": "LGA", "STE_NAME26": "State"})
    lga.geometry = lga.simplify(0.001)
    g = lga[["LGA", "State", "geometry"]].merge(pop, on="LGA")
    return g[[level, *YEARS, "geometry"]].dissolve(by=level, aggfunc="sum")


st.set_page_config(layout="wide")
st.markdown("<style>.block-container {padding: 1rem}</style>", unsafe_allow_html=True)

st.sidebar.title("Projected population growth")
level = LEVELS[st.sidebar.radio("Resolution", list(LEVELS))]
year = st.sidebar.select_slider("Year", YEARS[1:])

d = load(level)
prev = YEARS[YEARS.index(year) - 1]
d["Change (%)"] = (d[year] - d[prev]) / d[prev] * 100

fig = px.choropleth_map(d, geojson=d.geometry, locations=d.index, color="Change (%)",
                        color_continuous_scale="RdBu", color_continuous_midpoint=0, opacity=0.7,
                        map_style="carto-positron", center={"lat": -27, "lon": 134}, zoom=3.5, height=850)
fig.update_traces(marker_line_width=0.5)
fig.update_layout(margin=dict(l=0, r=0, t=0, b=0))
st.plotly_chart(fig, use_container_width=True)

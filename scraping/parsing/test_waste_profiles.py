import unittest
from copy import deepcopy

from waste_profiles import build_profile


def report(doc_id, observations=(), pages=(), *, year=None, status="ok"):
    return {
        "document": {
            "doc_id": doc_id,
            "file": f"subdir/{doc_id}.pdf",
            "report_period": str(year) if year is not None else None,
            "period_end_year": year,
        },
        "pages": [{"page": page, "text": text} for page, text in pages],
        "observations": list(observations),
        "processing_status": status,
    }


def organics(event_type, quote, *, page=1, date=None, precision="unknown", **extra):
    return dict(kind="organics", page=page, quote=quote, description=quote,
                event_type=event_type, date=date, date_precision=precision, **extra)


class WasteProfilesTests(unittest.TestCase):
    def test_empty_and_processing_gaps_remain_visible(self):
        self.assertEqual(build_profile("Test", [])["fogo_profile"]["status"], "unknown")
        result = build_profile("Test", [report("failed", status="conversion_failed"),
                                        report("no-match", status="no_matches")])
        self.assertEqual(result["lga"], "Test")
        self.assertEqual([item["processing_status"] for item in result["documents"]],
                         ["conversion_failed", "no_matches"])
        self.assertEqual([item["status"] for item in result["fogo_status_by_report"]],
                         ["unknown", "unknown"])

    def test_page_checks_do_not_find_a_quote_on_another_page_or_across_pages(self):
        operational = organics("fogo_operational", "FOGO is operational", page=1)
        fabricated = organics("fogo_full_rollout", "Service began", page=2)
        normalized = organics("fogo_trial", "A trial is underway", page=3)
        missing = organics("fogo_not_offered", "", page=99)
        result = build_profile("Test", [report("a", [operational, fabricated, normalized, missing], [
            (1, "FOGO is"), (2, "operational. FOGO is operational. Service"),
            (3, "began. A trial\n is underway")])])
        self.assertEqual(result["quote_check_summary"], {"exact": 0, "fuzzy": 1, "not_found": 3})
        self.assertEqual(result["fogo_profile"]["status"], "trial")
        self.assertEqual(len(result["organics_timeline"]), 4)
        self.assertEqual(len(result["fogo_profile"]["evidence_event_ids"]), 1)

    def test_waste_is_auditable_and_preserves_as_printed_values(self):
        waste = dict(kind="waste", page=4, quote="Residual | 1,250.0 | t", description="Residual",
                     category="collected", waste_stream="residual", value="1,250.0", unit="t", period="2024")
        wrong_page = dict(waste, page=5)
        source = report("a", [waste, wrong_page, waste], [(4, "| Residual | 1,250.0 | t |")])
        before = deepcopy(source)
        result = build_profile("Test", [source])
        self.assertEqual(source, before)
        self.assertEqual(result, build_profile("Test", [source]))
        items = result["waste_data"]
        self.assertEqual([item["quote_check"] for item in items], ["exact", "not_found", "exact"])
        self.assertTrue(all(item["value"] == "1,250.0" and item["doc_id"] == "a"
                            and item["file"] == "subdir/a.pdf" for item in items))
        self.assertEqual(len({item["event_id"] for item in items}), 3)
        self.assertEqual(result["fogo_profile"]["status"], "unknown")

    def test_a_dated_operational_service_is_an_upper_bound_not_a_launch(self):
        seen = organics("fogo_operational", "The standard FOGO service was operating in March 2024.",
                        date="2024-03", precision="month")
        result = build_profile("Test", [report("a", [seen], [(1, seen["quote"])], year=2025)])
        profile = result["fogo_profile"]
        self.assertEqual(profile["status"], "operational")
        self.assertIsNone(profile["rollout_bounds"]["earliest"])
        self.assertEqual(profile["rollout_bounds"]["latest"], "2024-03-31")
        self.assertEqual(profile["rollout_bounds"]["latest_event_ids"],
                         [result["organics_timeline"][0]["event_id"]])

    def test_explicit_launch_and_prior_denial_bound_rollout_but_trial_does_not(self):
        no = organics("fogo_not_offered", "FOGO was not offered on 15 June 2023.",
                      date="2023-06-15", precision="day")
        seen = organics("fogo_operational", "Standard FOGO was operating in December 2023.",
                        date="2023-12", precision="month")
        trial = organics("fogo_trial", "The pilot ran on 1 October 2023.",
                         date="2023-10-01", precision="day")
        result = build_profile("Test", [report("a", [no], [(1, no["quote"])]),
                                        report("b", [seen, trial], [(1, seen["quote"] + " " + trial["quote"])])])
        profile = result["fogo_profile"]
        self.assertEqual(profile["rollout_bounds"]["earliest"], "2023-06-15")
        self.assertEqual(profile["rollout_bounds"]["latest"], "2023-12-31")
        self.assertEqual(profile["status"], "operational")

    def test_overlapping_dates_do_not_resolve_opposing_status(self):
        no = organics("fogo_not_offered", "FOGO was not offered on 15 June 2023.",
                      date="2023-06-15", precision="day")
        launch = organics("fogo_full_rollout", "Standard FOGO rolled out in 2023.",
                          date="2023", precision="year")
        result = build_profile("Test", [report("a", [no, launch], [(1, no["quote"] + " " + launch["quote"])])])
        profile = result["fogo_profile"]
        self.assertEqual(profile["status"], "conflicting")
        self.assertEqual(profile["rollout_bounds"]["earliest"], "2023-01-01")

    def test_report_year_cannot_supply_event_date_or_resolve_contradictions(self):
        no = organics("fogo_not_offered", "FOGO is not offered.")
        bad = organics("fogo_operational", "The standard FOGO service operates in 2025.",
                       date="2025-02-30", precision="day")
        unsupported = organics("fogo_operational", "The standard FOGO service operates.",
                               date="2026", precision="year")
        result = build_profile("Test", [report("a", [no], [(1, no["quote"])], year=2020),
                                        report("b", [bad, unsupported], [(1, bad["quote"] + " " + unsupported["quote"])], year=2026)])
        self.assertEqual(result["fogo_profile"]["status"], "conflicting")
        self.assertIsNone(result["fogo_profile"]["rollout_bounds"]["latest"])
        self.assertEqual([item["date_support"] for item in result["organics_timeline"]],
                         ["undated", "unverified", "unverified"])

    def test_later_verified_status_does_not_hide_a_possible_cessation(self):
        yes = organics("fogo_full_rollout", "FOGO launched on 2022-02-01.",
                       date="2022-02-01", precision="day")
        no = organics("fogo_not_offered", "FOGO was not offered on 2023-02-01.",
                      date="2023-02-01", precision="day")
        result = build_profile("Test", [report("a", [yes, no], [(1, f'{yes["quote"]} {no["quote"]}')])])
        self.assertEqual(result["fogo_profile"]["status"], "not_offered")
        self.assertEqual(result["fogo_profile"]["rollout_bounds"]["earliest"], "2022-02-01")
        self.assertEqual(len(result["fogo_profile"]["status_history_conflict_event_ids"]), 2)

    def test_incompatible_launch_dates_have_no_combined_bounds(self):
        a = organics("fogo_full_rollout", "FOGO began in 2021.", date="2021", precision="year")
        b = organics("fogo_full_rollout", "FOGO began in 2023.", date="2023", precision="year")
        result = build_profile("Test", [report("a", [a, b], [(1, f'{a["quote"]} {b["quote"]}')])])
        bounds = result["fogo_profile"]["rollout_bounds"]
        self.assertIsNone(bounds["earliest"])
        self.assertIsNone(bounds["latest"])
        self.assertEqual(len(bounds["conflicting_event_ids"]), 2)

    def test_garden_only_is_not_a_negative_fogo_bound(self):
        garden = organics("garden_only", "Garden waste collection operated in 2022.",
                          date="2022", precision="year")
        launch = organics("fogo_full_rollout", "FOGO began in FY 2023–24.",
                          date="2024", precision="financial_year", period="2023–24")
        result = build_profile("Test", [report("a", [garden], [(1, garden["quote"])]),
                                        report("b", [launch], [(1, launch["quote"])])])
        self.assertEqual(result["fogo_status_by_report"][0]["status"], "garden_only")
        bounds = result["fogo_profile"]["rollout_bounds"]
        self.assertEqual((bounds["earliest"], bounds["latest"]), ("2023-01-01", "2024-12-31"))
        self.assertEqual(bounds["earliest_event_ids"], [result["organics_timeline"][1]["event_id"]])

    def test_different_scopes_are_not_combined_into_one_rollout_window(self):
        launch = organics("fogo_full_rollout", "Standard FOGO began in 2024 for apartments.",
                          date="2024", precision="year", service_scope="apartments")
        no = organics("fogo_not_offered", "FOGO was not offered to rural homes in 2023.",
                      date="2023", precision="year", service_scope="rural homes")
        result = build_profile("Test", [report("a", [launch, no], [
            (1, launch["quote"] + " " + no["quote"])])])
        profile = result["fogo_profile"]
        self.assertEqual(profile["status"], "conflicting")
        self.assertEqual(profile["rollout_bounds"]["earliest_event_ids"],
                         [event["event_id"] for event in result["organics_timeline"]
                          if event["quote"] == launch["quote"]])
        self.assertIsNone(profile["fogo_implementation_date"])

    def test_two_distinct_pages_with_the_same_number_are_ambiguous(self):
        seen = organics("fogo_operational", "FOGO operates.")
        result = build_profile("Test", [report("a", [seen], [(1, seen["quote"]), (1, "Other page")])])
        self.assertEqual(result["organics_timeline"][0]["quote_check"], "not_found")
        self.assertEqual(result["fogo_profile"]["status"], "unknown")


if __name__ == "__main__":
    unittest.main()

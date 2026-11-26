"""Build auditable profiles from report data supplied by the caller; no I/O."""

import calendar
from collections import Counter
from datetime import date
from hashlib import sha256
import json
import re
import unicodedata


_STANDARD = {
    "fogo_full_rollout": "operational",
    "fogo_operational": "operational",
    "fogo_not_offered": "not_offered",
}
_PHASES = (
    ("fogo_partial_rollout", "partial_rollout"),
    ("fogo_trial", "trial"),
    ("fogo_planned", "planned"),
    ("garden_only", "garden_only"),
)
_MONTHS = (
    "January February March April May June July August September October November December"
).split()
_YEAR_PAIR = r"(?<!\d)([0-9]{4})\s*[-–—/]\s*([0-9]{4}|[0-9]{2})(?!\d|[-/]\d)"
_FY = r"\b(?:fy\s*|financial year\s+(?:ending\s+)?)"


def _normalized(text):
    return " ".join(unicodedata.normalize("NFC", text).split())


def _contains_quote(text, quote):
    # A truncated word is not evidence even if its characters occur on the page.
    left = r"(?<!\w)" if re.match(r"\w", quote[0]) else ""
    right = r"(?!\w)" if re.match(r"\w", quote[-1]) else ""
    return re.search(left + re.escape(quote) + right, text) is not None


def _quote_check(text, quote):
    if text is None or not isinstance(quote, str) or not quote.strip():
        return "not_found"
    if _contains_quote(text, quote):
        return "exact"
    if _contains_quote(_normalized(text), _normalized(quote)):
        return "fuzzy"
    return "not_found"


def _iso_window(value):
    if not isinstance(value, str) or not re.fullmatch(r"[0-9]{4}(?:-[0-9]{2}){0,2}", value):
        return None
    try:
        year, *parts = map(int, value.split("-"))
        if len(parts) == 2:
            day = date(year, *parts)
            return day, day
        if parts:
            month = parts[0]
            return date(year, month, 1), date(year, month, calendar.monthrange(year, month)[1])
        return date(year, 1, 1), date(year, 12, 31)
    except ValueError:
        return None


def _financial_year_window(quote, year):
    pairs = set()
    for pattern in (_FY + _YEAR_PAIR, _YEAR_PAIR + r"\s+(?:fy|financial year)\b"):
        for match in re.finditer(pattern, quote):
            start, end = match.groups()
            first, last = int(start), int(start) + 1
            if (0 < first < 9999 and year in (first, last)
                    and end == str(last)[-len(end):]):
                pairs.add((first, last))
    if len(pairs) == 1:
        first, last = pairs.pop()
        # The contract does not specify a jurisdiction's financial-year calendar.
        return date(first, 1, 1), date(last, 12, 31)
    return None


def _ground_date(event):
    """Return inclusive outer dates only if that precision is visible in the quote."""
    value = event.get("date")
    precision = event.get("date_precision")
    window = _iso_window(value)
    if event["quote_check"] == "not_found" or not window:
        return None
    quote = _normalized(event["quote"]).casefold()
    first, _ = window
    if precision == "financial_year":
        return _financial_year_window(quote, first.year)
    if len(value) != {"day": 10, "month": 7, "year": 4}.get(precision):
        return None

    year = value[:4]
    month_name = _MONTHS[first.month - 1].lower()
    month = rf"(?:{month_name}|{month_name[:3]}\.?)"
    if precision == "day":
        day = rf"0?{first.day}(?:st|nd|rd|th)?" if first.day < 10 else rf"{first.day}(?:st|nd|rd|th)?"
        pattern = rf"{value}|{day} {month} {year}|{month} {day},? {year}"
    elif precision == "month":
        pattern = rf"{value}(?!-[0-9])|{month} {year}"
    else:
        # A split financial year is not evidence of a specific calendar year.
        quote = re.sub(_YEAR_PAIR, " ", quote)
        pattern = year
    return window if re.search(rf"(?<!\w)(?:{pattern})(?!\w)", quote) else None


def _scope(event):
    scope = event.get("service_scope")
    label = _normalized(scope).casefold() if isinstance(scope, str) else ""
    return "council-wide" if label in {"council-wide", "council wide", "lga-wide", "lga wide", "standard household kerbside"} else label


def _before(a, b, windows):
    """Different/unspecified scopes cannot stand in for explicitly named scopes."""
    left, right = windows.get(a["event_id"]), windows.get(b["event_id"])
    return left is not None and right is not None and _scope(a) == _scope(b) and left[1] < right[0]


def _ids(events):
    return [event["event_id"] for event in events]


def _status(events, windows):
    standard = [event for event in events if event["event_type"] in _STANDARD]
    reversals = set()
    if standard:
        latest = []
        for event in standard:
            label = _STANDARD[event["event_type"]]
            later_opposing = [other for other in standard
                              if _STANDARD[other["event_type"]] != label and _before(event, other, windows)]
            if not later_opposing:
                latest.append(event)
            elif label == "operational":
                reversals.update(_ids([event, *later_opposing]))
        labels = {_STANDARD[event["event_type"]] for event in latest}
        status = next(iter(labels)) if len(labels) == 1 else "conflicting"
        if status == "conflicting":
            reversals.update(_ids(latest))
        confidence = "none" if status == "conflicting" else "low" if reversals else "moderate"
    else:
        status, confidence, latest = "unknown", "none", []
        for event_type, label in _PHASES:
            latest = [event for event in events if event["event_type"] == event_type]
            if latest:
                status, confidence = label, "low"
                break
    return {
        "status": status,
        "confidence": confidence,
        "evidence_event_ids": _ids(latest),
        "status_history_conflict_event_ids": [key for key in _ids(standard) if key in reversals],
    }


def _rollout_bounds(events, windows):
    """Infer inclusive dates for the rollout, not for the reporting period.

    A launch can give both edges; an operational sighting gives only an upper
    edge. An earlier denial can add a lower edge for the same scope, but only
    if all positive sightings can reliably be placed after it.
    """
    bounds = {"earliest": None, "latest": None, "earliest_event_ids": [],
              "latest_event_ids": [], "conflicting_event_ids": [], "confidence": "none"}
    positives = [event for event in events if _STANDARD.get(event["event_type"]) == "operational"]
    dated = [event for event in positives if event["event_id"] in windows]
    if not dated:
        return bounds
    if len({_scope(event) for event in positives}) > 1:
        bounds["conflicting_event_ids"] = _ids(positives)
        return bounds
    negatives = [event for event in events if event["event_type"] == "fogo_not_offered"]
    lower_candidates, upper_candidates = [], []
    for event in dated:
        start, end = windows[event["event_id"]]
        upper_candidates.append((end, event["event_id"]))
        if event["event_type"] == "fogo_full_rollout":
            lower_candidates.append((start, event["event_id"]))
    if not any(_before(yes, no, windows) for yes in dated for no in negatives):
        for no in negatives:
            if all(_before(no, yes, windows) for yes in positives):
                # The service could have started later on the same calendar day.
                lower_candidates.append((windows[no["event_id"]][0], no["event_id"]))

    latest = min(day for day, _ in upper_candidates)
    earliest = max((day for day, _ in lower_candidates), default=None)
    latest_ids = [key for day, key in upper_candidates if day == latest]
    earliest_ids = [key for day, key in lower_candidates if day == earliest]
    if earliest is not None and earliest > latest:
        bounds["conflicting_event_ids"] = list(dict.fromkeys(earliest_ids + latest_ids))
        return bounds
    return dict(bounds, earliest=earliest.isoformat() if earliest is not None else None,
                latest=latest.isoformat(), earliest_event_ids=earliest_ids,
                latest_event_ids=latest_ids, confidence="moderate" if earliest is not None else "low")


def _published_status(summary):
    return {"trial": "trial_only", "partial_rollout": "unclear", "garden_only": "no_evidence",
            "unknown": "no_evidence", "conflicting": "unclear"}.get(summary["status"], summary["status"])


def _profile_fields(profile, supported, windows):
    standard = [event for event in supported if _scope(event) in {"", "council-wide"}]
    bounds = _rollout_bounds(standard, windows)
    conflict_ids = set(bounds["conflicting_event_ids"] + profile["rollout_bounds"]["conflicting_event_ids"]
                       + profile["status_history_conflict_event_ids"])
    launches = [event for event in standard if event["event_type"] == "fogo_full_rollout"
                and event["event_id"] in windows]
    # Do not publish a date from mutually inconsistent direct launch windows,
    # even when a loosely reported sighting happens to overlap one of them.
    value = precision = None
    if launches and not bounds["conflicting_event_ids"] and bounds["latest"] is not None:
        earliest, latest = bounds["earliest"], bounds["latest"]
        matching = [event for event in launches if tuple(day.isoformat() for day in
                    windows[event["event_id"]]) == (earliest, latest)]
        if matching and len({(event["date"], event["date_precision"]) for event in matching}) == 1:
            value, precision = matching[0]["date"], matching[0]["date_precision"]

    support_ids = set(profile["evidence_event_ids"] + bounds["earliest_event_ids"] + bounds["latest_event_ids"])

    def references(ids):
        return [{"event_id": event["event_id"], "event_type": event["event_type"],
                 "evidence": event["evidence"]} for event in supported if event["event_id"] in ids]

    def summaries(event_type):
        return "; ".join(dict.fromkeys(event["description"] for event in supported
                                       if event["event_type"] == event_type)) or None

    status = _published_status(profile)
    if status == "operational" and not any(event["event_type"] in {"fogo_full_rollout", "fogo_operational"}
                                           for event in standard):
        status = "unclear"
    reasoning = (
        "Conflicting evidence retained; see the linked events." if conflict_ids else
        "A documented standard-service launch supports this date." if value else
        "The evidence bounds rollout but does not establish a launch date." if bounds["latest"] else
        "Evidence establishes this reported status, but not a rollout date." if status != "no_evidence" else
        "No usable evidence establishes a household FOGO service status in the reports examined."
    )
    confidence = profile["confidence"]
    if (value and not conflict_ids and all(event["quote_check"] == "exact" for event in launches)):
        confidence = "high"
    return dict(profile, fogo_status=status, fogo_implementation_date=value,
                date_precision=precision or ("bounded" if bounds["latest"] else "unknown"),
                earliest_possible=bounds["earliest"] if value is None else None,
                latest_possible=bounds["latest"] if value is None else None,
                trial_summary=summaries("fogo_trial"), pre_fogo_organics=summaries("garden_only"),
                confidence=confidence, reasoning=reasoning, supporting_evidence=references(support_ids),
                conflicting_evidence=references(conflict_ids))


def build_profile(lga: str, reports: list[dict]) -> dict:
    """Summarize observed FOGO status (not necessarily current) and retain the audit trail.

    Report metadata is retained, but never fills in a missing event date. Report
    and observation order are preserved; lists of IDs link decisions to evidence.
    """
    documents, statuses, timeline, waste, supported = [], [], [], [], []
    checks = dict.fromkeys(("exact", "fuzzy", "not_found"), 0)
    duplicates, windows = Counter(), {}
    for report in reports:
        document = report["document"]
        doc_id, file = document["doc_id"], document["file"]
        processing_status = report["processing_status"]
        documents.append(dict(document, processing_status=processing_status))
        pages = {}
        for page in report["pages"]:
            number = page["page"]
            if type(number) is int and number > 0:
                # Duplicate numbers leave the physical page identity ambiguous.
                pages[number] = None if number in pages else page["text"]
        report_events = []
        for observation in report["observations"]:
            number = observation["page"]
            quote_check = _quote_check(pages.get(number) if type(number) is int else None,
                                       observation["quote"])
            checks[quote_check] += 1
            identity = json.dumps([doc_id, file, observation], sort_keys=True, ensure_ascii=False)
            fingerprint = sha256(identity.encode("utf-8")).hexdigest()
            duplicates[fingerprint] += 1
            event_id = f"{fingerprint}-{duplicates[fingerprint]}"
            event = dict(observation, doc_id=doc_id, file=file, event_id=event_id, quote_check=quote_check)
            event["evidence"] = dict(doc_id=doc_id, file=file, page=number,
                                     quote=observation["quote"], quote_check=quote_check)
            if event["kind"] == "waste":
                waste.append(event)
            elif event["kind"] == "organics":
                window = _ground_date(event)
                if window:
                    windows[event_id] = window
                event["date_support"] = ("verified" if window else
                                         "undated" if event.get("date") is None else "unverified")
                timeline.append(event)
                if quote_check != "not_found":
                    report_events.append(event)
        supported.extend(report_events)
        statuses.append({"doc_id": doc_id, "file": file, "processing_status": processing_status,
                         "report_period": document.get("report_period"),
                         "period_end_year": document.get("period_end_year"),
                         **_status(report_events, windows)})

    profile = _status(supported, windows)
    profile["rollout_bounds"] = _rollout_bounds(supported, windows)
    for status in statuses:
        status["fogo_status"] = _published_status(status)
    statuses.sort(key=lambda status: (status["period_end_year"] or 10000, status["report_period"] or "",
                                      status["doc_id"]))
    timeline.sort(key=lambda event: windows.get(event["event_id"], (date.max,))[0])
    return {"lga": lga, "fogo_profile": _profile_fields(profile, supported, windows),
            "fogo_status_by_report": statuses, "organics_timeline": timeline, "waste_data": waste, "documents": documents,
            "quote_check_summary": checks}

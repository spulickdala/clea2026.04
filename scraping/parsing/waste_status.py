"""Publish an offline, roster-anchored national waste status CSV."""

from collections import Counter, defaultdict
import csv
from pathlib import Path, PurePosixPath
import re
from tempfile import NamedTemporaryFile
import unicodedata


_ROSTER_FIELDS = ('LGA code (2025)', 'LGA name (2025)', 'State')
_COUNT_FIELDS = ('linked_pdfs', 'converted_pdfs', 'mined_pdfs', 'pending_pdfs',
                 'failed_pdfs', 'review_pdfs')
_DETAIL_FIELDS = ('latest_report_period', 'fogo_status', 'fogo_implementation_date',
                  'profile_path')
_OUTPUT_FIELDS = ('lga_code', 'lga_name', 'state', 'is_unincorporated',
                  'council_id', 'council_name', 'match_status', 'match_candidates',
                  'progress_status', *_COUNT_FIELDS, *_DETAIL_FIELDS)
_CODE = re.compile(r'[0-9]{5}')
_COUNCIL_ID = re.compile(r'[A-Za-z0-9][A-Za-z0-9_-]*')
_STATES = {
    'new south wales': 'nsw', 'victoria': 'vic', 'queensland': 'qld',
    'south australia': 'sa', 'western australia': 'wa', 'tasmania': 'tas',
    'northern territory': 'nt', 'australian capital territory': 'act',
    'other territories': 'ot',
}
_TYPE_TAGS = {
    'a': '', 'c': 'city', 's': 'shire', 'm': 'municipal', 'dc': 'district',
    'b': 'borough', 't': 'town', 'r': 'regional', 'rc': 'regional',
    'regc': 'regional', 'ac': 'aboriginal',
}
_TYPE_WORDS = '|'.join(sorted(set(_TYPE_TAGS.values()) - {''}))
_NAME_PREFIX = re.compile(rf'({_TYPE_WORDS}|municipality)(?: council)? of (.+)')
_NAME_SUFFIX = re.compile(rf'(.+?) ({_TYPE_WORDS}) council')
_NATIONAL_TOTAL = {'australia', 'australia total', 'total australia', 'australia (total)'}


def _normal(text):
    text = unicodedata.normalize('NFC', text.casefold())
    text = re.sub(r"['’]", '', text.replace('&', ' and '))
    return ' '.join(re.findall(r'[^\W_]+', text))


def _state_key(label):
    key = _normal(label)
    return _STATES.get(key, key)


def _name_key(label):
    tag = re.search(r'\(([a-z]+)\)\s*$', label, re.I)
    if tag and tag[1].lower() in _TYPE_TAGS:
        return _normal(label[:tag.start()]), _TYPE_TAGS[tag[1].lower()]
    name = _normal(label)
    if prefix := _NAME_PREFIX.fullmatch(name):
        kind, base = prefix.groups()
        return base, 'municipal' if kind == 'municipality' else kind
    if suffix := _NAME_SUFFIX.fullmatch(name):
        return suffix.groups()
    return name.removesuffix(' council'), ''


def _read_roster(path):
    result = {}
    with path.open(encoding='utf-8-sig', newline='') as stream:
        reader = csv.reader(stream, strict=True)
        for row in reader:
            headers = [field.strip() for field in row]
            if all(field in headers for field in _ROSTER_FIELDS):
                if any(headers.count(field) != 1 for field in _ROSTER_FIELDS):
                    raise ValueError('roster has duplicate required columns')
                columns = [headers.index(field) for field in _ROSTER_FIELDS]
                break
        else:
            raise ValueError('roster is missing 2025 LGA headers')
        for row in reader:
            if not any(field.strip() for field in row):
                continue
            code, name, state = (row[i] if i < len(row) else '' for i in columns)
            total_name = name.strip().casefold()
            if not code and (total_name in _NATIONAL_TOTAL or (
                    total_name in {'', 'total'} and state.strip().casefold() in _NATIONAL_TOTAL)):
                continue
            if not _CODE.fullmatch(code):
                raise ValueError(f'invalid LGA code at roster line {reader.line_num}: {code!r}')
            if code in result:
                raise ValueError(f'duplicate LGA code in roster: {code}')
            result[code] = (name, state)
    return result


def _dict_reader(stream, required, label):
    reader = csv.DictReader(stream, strict=True)
    fields = reader.fieldnames or []
    if missing := set(required) - set(fields):
        raise ValueError(f'{label} missing required columns: {", ".join(sorted(missing))}')
    if len(fields) != len(set(fields)):
        raise ValueError(f'{label} has duplicate columns')
    return reader


def _registered_pdf(raw):
    # Count manifest paths, not verified files. Never resolve or stat a PDF.
    if not raw or '\\' in raw or '\0' in raw or re.match(r'[A-Za-z]:', raw):
        return None
    path = PurePosixPath(raw)
    if path.is_absolute() or '..' in path.parts or path.suffix.lower() != '.pdf':
        return None
    return path.relative_to('reports') if path.parts[0] == 'reports' else path


def _read_manifest(path):
    labels = defaultdict(Counter)
    identities = defaultdict(set)
    paths = defaultdict(set)
    with path.open(encoding='utf-8-sig', newline='') as stream:
        reader = _dict_reader(stream, ('council_id', 'council_name', 'state_territory'), 'manifest')
        has_paths = 'local_path' in reader.fieldnames
        for row in reader:
            council = row['council_id'] or ''
            if not _COUNCIL_ID.fullmatch(council):
                raise ValueError(f'invalid council_id at manifest line {reader.line_num}: {council!r}')
            label = row['council_name'] or ''
            counts = labels[council]
            if label.strip():
                counts[label] += 1
            state = _state_key(row['state_territory'] or '')
            name, kind = _name_key(label)
            if name and state:
                identities[council].add((state, name, kind))
            if registered := _registered_pdf(row.get('local_path')):
                paths[council].add(registered)
    names = {council: min(counts, key=lambda name: (-counts[name], name), default='')
             for council, counts in labels.items()}
    coverage = {council: len(paths[council]) for council in names} if has_paths else {}
    return names, identities, coverage


def _read_aliases(path, areas, councils):
    by_code = {}
    claimed = set()
    if path is None:
        return by_code
    with path.open(encoding='utf-8-sig', newline='') as stream:
        for row in _dict_reader(stream, ('lga_code', 'council_id'), 'aliases'):
            code, council = row['lga_code'] or '', row['council_id'] or ''
            if not _CODE.fullmatch(code):
                raise ValueError(f'invalid alias LGA code: {code!r}')
            if code not in areas:
                raise ValueError(f'unknown alias LGA code: {code}')
            if council not in councils:
                raise ValueError(f'unknown alias council_id: {council!r}')
            if code in by_code:
                raise ValueError(f'duplicate alias LGA code: {code}')
            if council in claimed:
                raise ValueError(f'duplicate alias council_id: {council}')
            by_code[code] = council
            claimed.add(council)
    return by_code


def _match_areas(areas, identities, aliases):
    index = defaultdict(set)
    conflicts = set()
    for council, names in identities.items():
        if (len({(state, name) for state, name, _ in names}) > 1
                or len({kind for _, _, kind in names if kind}) > 1):
            conflicts.add(council)
        for state, name, kind in names:
            index[state, name].add((council, kind))

    candidates = {}
    reverse = Counter()
    claimed = set(aliases.values())
    for code, (label, state) in areas.items():
        if code in aliases:
            continue
        name, kind = _name_key(label)
        matches = {council for council, other_kind in index[_state_key(state), name]
                   if not kind or not other_kind or kind == other_kind}
        candidates[code] = matches
        reverse.update(matches - claimed)

    for code in areas:
        if code in aliases:
            yield 'alias', aliases[code], ''
            continue
        matches = candidates[code]
        available = matches - claimed
        if len(available) == 1:
            council = next(iter(available))
            if reverse[council] == 1 and council not in conflicts:
                yield 'matched', council, ''
                continue
        yield ('ambiguous' if matches else 'unmatched'), '', ';'.join(sorted(matches))


def _status_fields(council, snapshots, coverage):
    if not council:
        return {'progress_status': 'not_matched'}
    snapshot = snapshots.get(council, {})
    fields = {key: snapshot.get(key) for key in (*_COUNT_FIELDS, *_DETAIL_FIELDS)}
    for key in _COUNT_FIELDS:
        count = fields[key]
        if count is not None and (type(count) is not int or count < 0):
            raise ValueError(f'{council}: {key} must be a non-negative integer or None')
    if fields['linked_pdfs'] is None:
        fields['linked_pdfs'] = coverage.get(council)
    fields['progress_status'] = _progress(fields)
    return fields


def _progress(fields):
    for issue in ('review', 'failed', 'pending'):
        if fields[f'{issue}_pdfs']:
            return issue
    linked, converted, mined = (fields[key] for key in _COUNT_FIELDS[:3])
    if mined:
        return 'mined' if mined == linked else 'partial'
    if converted:
        return 'converted' if converted == linked else 'partial'
    if linked is None:
        return 'unknown'
    return 'linked' if linked else 'no_links'


def _publish(output, rows):
    output.parent.mkdir(parents=True, exist_ok=True)
    temporary = None
    try:
        with NamedTemporaryFile(mode='w', encoding='utf-8', newline='',
                                dir=output.parent, delete=False) as stream:
            temporary = Path(stream.name)
            writer = csv.DictWriter(stream, fieldnames=_OUTPUT_FIELDS)
            writer.writeheader()
            writer.writerows(rows)
        temporary.replace(output)
    finally:
        if temporary is not None:
            temporary.unlink(missing_ok=True)


def write_status(roster: Path, manifest: Path, snapshots: dict, output: Path,
                 *, aliases: Path | None = None) -> dict:
    """Atomically write a UTF-8 CSV in roster order and tally observed statuses.

    Aliases must uniquely pair a roster code and manifest council ID. Without
    an alias, only a one-to-one state/name match is assigned. Candidates for
    ambiguous rows are sorted and separated by semicolons.

    Snapshots are keyed by council ID, with optional non-negative integer
    *_pdfs counts and optional detail fields. Missing/None fields are blank
    except linked_pdfs, which falls back to registered manifest paths if the
    column is present. The writer does not open PDFs or profile paths.

    Return {'rows': int, 'match': {status: int}, 'progress': {status: int}}.
    Progress prioritizes review, failed, then pending; otherwise mined or
    converted if that positive count equals linked_pdfs, partial if it does
    not, and linked/no_links/unknown for positive/zero/unknown link counts.
    Unassigned rows have not_matched progress and no snapshot fields.
    """
    areas = _read_roster(roster)
    councils, identities, coverage = _read_manifest(manifest)
    by_alias = _read_aliases(aliases, areas, councils)
    rows = [dict(lga_code=code, lga_name=name, state=state,
                 is_unincorporated=str(bool(re.search(r'\bunincorp(?:orated)?\b', name, re.I))).lower(),
                 council_id=council, council_name=councils.get(council, ''),
                 match_status=match, match_candidates=candidates,
                 **_status_fields(council, snapshots, coverage))
            for (code, (name, state)), (match, council, candidates) in
            zip(areas.items(), _match_areas(areas, identities, by_alias), strict=True)]
    _publish(output, rows)
    return {'rows': len(rows),
            'match': dict(Counter(row['match_status'] for row in rows)),
            'progress': dict(Counter(row['progress_status'] for row in rows)),
            'unassigned_manifest_councils': sorted(set(councils) - {row['council_id'] for row in rows})}

"""Offline, source-specific seed compilation. No HTTP calls."""
import csv
import json
import re
import subprocess
import unicodedata
from pathlib import Path
from urllib.parse import urlsplit, urlunsplit

from bs4 import BeautifulSoup

SEED_COLUMNS = 'council_id,council_name,state_territory,lga_code,lga_code_year,seed_url,canonical_url,source_file,source_reference,active_from,active_to,predecessor_ids,successor_ids,validation_status,notes'.split(',')
AUDIT_COLUMNS = ['source_file', 'source_reference', 'council_name', 'extracted_url', 'decision', 'notes']


def slug(name):
    text = unicodedata.normalize('NFKD', name).encode('ascii', 'ignore').decode().lower()
    return re.sub(r'[^a-z0-9]+', '-', text).strip('-')


def canonical(url):
    if not url:
        return ''
    value=url.strip().rstrip('|')
    if re.search(r'\s', value):
        return ''
    try:
        p = urlsplit(value)
        host=p.hostname
    except ValueError:
        return ''
    if p.scheme.lower() not in ('http', 'https') or not host or '.' not in host or p.username or p.password:
        return ''
    return urlunsplit((p.scheme.lower(), p.netloc.lower(), p.path or '/', p.query, ''))


def parse_wa_layout(text):
    """Yield page/name/literal URL/line from expanded, two-column Poppler layout."""
    row = re.compile(r'\b(City of|Town of|Shire of)\s{2,}(.+?)\s{2,}\(08\)\s+\d{4}\s+\d{4}')
    prefix = re.compile(r'\b(?:City of|Town of|Shire of)\s{2,}\S')
    for page_no, page in enumerate(text.split('\f'), 1):
        for line in page.splitlines():
            matches = list(row.finditer(line))
            if len(matches) != len(list(prefix.finditer(line))):
                raise ValueError(f'Unmatched WA council-like PDF row on page {page_no}: {line}')
            for index, match in enumerate(matches):
                segment = line[match.end():matches[index+1].start() if index+1<len(matches) else len(line)]
                url = re.search(r'https?://', segment)
                raw_url = segment[url.start():].strip() if url else ''
                name = match[1] + ' ' + ' '.join(match[2].split())
                yield page_no, name, raw_url, line.strip()


def extract(input_dir, output, audit_path, supplement=None):
    input_dir, output, audit_path = map(Path, (input_dir, output, audit_path))
    entries, audit = {}, []

    def add(state, name, url, file, ref, *, code='', note='', directory=False):
        name = ' '.join(name.split())
        url = url.strip()
        ident = state.lower() + '-' + slug(name)
        if not name or not slug(name):
            return
        decision = 'needs_resolution' if directory or not canonical(url) else 'unvalidated'
        seed = '' if directory else url
        row = dict.fromkeys(SEED_COLUMNS, '')
        row.update(council_id=ident, council_name=name, state_territory=state, lga_code=code,
                   seed_url=seed, canonical_url=canonical(seed), source_file=file,
                   source_reference=ref, validation_status=decision, notes=note)
        audit.append(dict(source_file=file, source_reference=ref, council_name=name,
                          extracted_url=url, decision=decision, notes=note))
        if ident in entries:
            prior = entries[ident]
            for key, value in [('source_file', file), ('source_reference', ref)]:
                parts = prior[key].split(';')
                if value not in parts:
                    prior[key] += ';' + value
            if prior['seed_url'] != seed and seed:
                prior['notes'] = (prior['notes'] + '; ' if prior['notes'] else '') + 'Additional observed URL: ' + seed
        else:
            entries[ident] = row

    def soup(filename):
        return BeautifulSoup((input_dir / filename).read_text(encoding='utf-8'), 'html.parser')

    nsw = 'NSW Council Links.html'
    for a in soup(nsw).select('td a[href^="http"]'):
        name = a.get_text(' ', strip=True)
        if re.search(r'\b(Council|Shire|City|Municipality)\b', name, re.I):
            add('NSW', name, a['href'], nsw, 'table council link')

    vic = 'Council contacts list | Vic Councils.html'
    for td in soup(vic).select('#table19340 td'):
        heading = td.find('strong')
        links = [a for a in td.select('a[href^="http"]') if a.get_text(' ', strip=True) == heading.get_text(' ', strip=True)] if heading else []
        if heading:
            add('VIC', heading.get_text(' ', strip=True), links[0]['href'] if links else '', vic, 'table19340 cell', note='Website link absent in cell' if not links else '')

    tas = 'Find your local council | LGA Tasmania.html'
    container = soup(tas).select_one('#content_container_323698')
    paragraphs = container.select('p')
    for index, p in enumerate(paragraphs):
        if 'Click on the following council names' in p.get_text(' ', strip=True):
            for a in paragraphs[index + 1].select('a[href^="http"]'):
                add('TAS', a.get_text(' ', strip=True), a['href'], tas, 'council links paragraph')

    nt = 'Membership - LGANT.html'
    for box in soup(nt).select('.elementor-image-box-wrapper'):
        title = box.select_one('.elementor-image-box-title a[href]')
        if title:
            add('NT', title.get_text(' ', strip=True), title['href'], nt, 'member image box title')

    sa = 'SA councils list and map | LGA South Australia.html'
    for li in soup(sa).select('li.sacouncils-listing-item'):
        a = li.select_one('a[href]')
        if a:
            add('SA', a.get_text(' ', strip=True), a['href'], sa, 'sacouncils-listing-item', directory=True,
                note='Association directory detail link, not a council website; manual resolution required')

    qld = 'Search the local government directory | Local Government, Water and Volunteers.html'
    html = (input_dir / qld).read_text(encoding='utf-8')
    match = re.search(r'let matrixData\s*=\s*(\{.*?\})\s*;\s*let matrix_lga_JSON', html, re.S)
    if not match:
        raise ValueError('QLD embedded matrixData missing')
    # JS source includes escaped apostrophes (not valid JSON), but otherwise contains JSON.
    data = json.loads(match[1].replace("\\'", "'"))
    for item in data['lgas']:
        add('QLD', item['name'], item.get('contact_url') or '', qld,
            'matrixData.lgas lga_code=' + str(item.get('lga_code', '')),
            note='Directory-specific LGA code (not verified ABS geographical code); code year unknown')

    pdf = input_dir / 'walga_lgas.pdf'
    command = ['pdftotext', '-layout', '-x', '-2000', '-y', '-2000', '-W', '6000', '-H', '6000', str(pdf), '-']
    try:
        result = subprocess.run(command, capture_output=True, text=True, check=True)
    except FileNotFoundError as exc:
        raise RuntimeError('WA PDF extraction requires Poppler pdftotext (macOS: brew install poppler)') from exc
    except subprocess.CalledProcessError as exc:
        raise RuntimeError('WA PDF layout extraction failed; inspect the source PDF') from exc
    for page_no, name, raw_url, line in parse_wa_layout(result.stdout):
        note='External territory council listed in WA directory; administrative and historical coverage not established' if name in ('Shire of Christmas Island','Shire of Cocos (Keeling) Islands') else ''
        if raw_url and not canonical(raw_url):
            note += ('; ' if note else '') + f'Malformed source PDF website, manual URL resolution required: {raw_url}'
        add('WA', name, raw_url, pdf.name, f'page {page_no}',
            note=note or ('PDF website missing or unparseable' if not raw_url else ''))

    if supplement:
        with Path(supplement).open(newline='', encoding='utf-8-sig') as f:
            reader = csv.DictReader(f)
            if reader.fieldnames != SEED_COLUMNS:
                raise ValueError('Supplement must use exact seed CSV schema')
            for row in reader:
                ident = row['council_id']
                if not ident or ident != row['state_territory'].lower() + '-' + slug(row['council_name']):
                    raise ValueError('Supplement council_id must match state-name slug')
                if not row['source_file'] or not row['source_reference']:
                    raise ValueError('Supplement provenance required')
                if row['seed_url'] and not canonical(row['seed_url']):
                    raise ValueError('Supplement seed URL invalid')
                row['canonical_url'] = canonical(row['seed_url'])
                if row['seed_url'] and row['validation_status'] == 'validated':
                    row['validation_status'] = 'unvalidated'
                    row['notes'] = (row['notes'] + '; ' if row['notes'] else '') + 'Supplement requires opt-in network validation'
                if ident in entries:
                    old = entries[ident]
                    if row['seed_url'] and old['seed_url'] and row['seed_url'] != old['seed_url']:
                        raise ValueError('Conflicting supplement URL for ' + ident)
                    for key in SEED_COLUMNS:
                        if key in ('source_file', 'source_reference'):
                            old[key] += ';' + row[key]
                        elif row[key] and (not old[key] or key in ('seed_url', 'canonical_url', 'validation_status', 'notes')):
                            old[key] = row[key]
                else:
                    entries[ident] = row
                audit.append(dict(source_file=row['source_file'], source_reference=row['source_reference'], council_name=row['council_name'], extracted_url=row['seed_url'], decision=row['validation_status'], notes='manual supplement'))

    output.parent.mkdir(parents=True, exist_ok=True)
    audit_path.parent.mkdir(parents=True, exist_ok=True)
    rows = [entries[k] for k in sorted(entries)]
    for path, columns, values in ((output, SEED_COLUMNS, rows), (audit_path, AUDIT_COLUMNS, sorted(audit, key=lambda r: (r['source_file'], r['source_reference'], r['council_name'])))):
        with path.open('w', newline='', encoding='utf-8') as f:
            writer = csv.DictWriter(f, fieldnames=columns)
            writer.writeheader()
            writer.writerows(values)
    return rows

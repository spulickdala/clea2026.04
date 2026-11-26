import csv
from pathlib import Path

from src.python.seeds import extract, parse_wa_layout, SEED_COLUMNS

ROOT = Path(__file__).resolve().parents[2]


def test_real_sources_offline_and_deterministic(tmp_path):
    out = tmp_path / 'seeds.csv'
    audit = tmp_path / 'audit.csv'
    rows = extract(ROOT / 'data/lgas', out, audit)
    assert list(csv.DictReader(out.open())) == rows
    assert out.read_bytes() == (extract(ROOT / 'data/lgas', out, audit) and out.read_bytes())
    assert list(rows[0]) == SEED_COLUMNS
    assert len({r['council_id'] for r in rows}) == len(rows)
    assert any(r['council_name'] == 'Alpine Shire Council' and r['seed_url'] == 'https://www.alpineshire.vic.gov.au/' for r in rows)
    assert any(r['council_name'] == "Break O'Day Council" and r['state_territory'] == 'TAS' for r in rows)
    assert any(r['council_name'] == 'Aurukun Shire Council' and r['lga_code'] == '' and 'lga_code=250' in r['source_reference'] for r in rows)
    assert any(r['council_name'] == 'City of Albany' and r['state_territory'] == 'WA' for r in rows)
    assert all(any(r['council_name'] == name and r['seed_url'] == url for r in rows) for name,url in (
        ('Shire of Bridgetown-Greenbushes','https://Bridgetown.wa.gov.au'),
        ('Shire of Wyndham-East Kimberley','https://swek.wa.gov.au')))
    for name,raw in (('Shire of Broomehill-Tambellup','http://ShireBT.wa.gov.au'),
                     ('Shire of Tammin','https://Tammin.wa.gov.au'),
                     ('Shire of Toodyay','https://Toodyay.wa.gov.au'),
                     ('Shire of Yalgoo','https://Yalgoo.wa.gov.au'),
                     ('Shire of York','https://York.wa.gov.au')):
        row=next(r for r in rows if r['council_name']==name)
        assert row['seed_url']==raw and row['canonical_url'] and row['validation_status']=='unvalidated'
    assert all(any(r['council_name']==name and r['state_territory']=='WA' for r in rows) for name in
               ('Town of Cambridge','Town of Claremont','Town of Cottesloe','Town of East Fremantle',
                'Town of Mosman Park','Town of Port Hedland','Town of Victoria Park','Shire of Chapman Valley'))
    assert all('external territory' in r['notes'].lower() for r in rows if r['council_name'] in ('Shire of Christmas Island', 'Shire of Cocos (Keeling) Islands'))
    assert any(r['council_name'] == 'Adelaide Hills Council' and r['seed_url'] == '' and r['validation_status'] == 'needs_resolution' for r in rows)
    assert all('lga.sa.gov.au/sa-councils/councils-listing/' not in r['seed_url'] for r in rows)
    assert any(r['state_territory'] == 'NT' and r['council_name'] == 'City of Darwin' for r in rows)
    assert list(csv.DictReader(audit.open()))
    assert len([r for r in rows if r['state_territory']=='WA'])==139


def test_canonical_rejects_malformed_whitespace_and_single_letter_hosts():
    from src.python.seeds import canonical
    assert canonical('https://T ammin.wa.gov.au')==''
    assert canonical('https://T')==''
    assert canonical('http://ShireBT')==''


def test_layout_parser_keeps_literal_malformed_url_for_review():
    text='Shire of    Testville    (08) 1234 5678  office@example.invalid    https://T estville.wa.gov.au\n'
    assert list(parse_wa_layout(text)) == [(1,'Shire of Testville','https://T estville.wa.gov.au','Shire of    Testville    (08) 1234 5678  office@example.invalid    https://T estville.wa.gov.au')]


def test_layout_parser_fails_loudly_on_unmatched_council_line():
    import pytest
    with pytest.raises(ValueError,match='Unmatched WA'):
        list(parse_wa_layout('Shire of    Testville    telephone missing  https://testville.wa.gov.au'))


def test_supplement_requires_explicit_identity_and_preserves_source(tmp_path):
    supplement = tmp_path / 'extra.csv'
    with supplement.open('w') as f:
        writer = csv.DictWriter(f, fieldnames=SEED_COLUMNS)
        writer.writeheader()
        writer.writerow({'council_id': 'act-example-council', 'council_name': 'Example Council', 'state_territory': 'ACT', 'seed_url': 'https://example.test/', 'source_file': 'manual', 'source_reference': 'archive', 'validation_status': 'unvalidated'})
    rows = extract(ROOT / 'data/lgas', tmp_path / 's.csv', tmp_path / 'a.csv', supplement)
    assert any(r['council_id'] == 'act-example-council' for r in rows)


def test_supplement_resolves_directory_without_losing_provenance(tmp_path):
    supplement=tmp_path/'supplement.csv'
    with supplement.open('w', newline='') as f:
        writer=csv.DictWriter(f,fieldnames=SEED_COLUMNS);writer.writeheader()
        writer.writerow({'council_id':'sa-adelaide-hills-council','council_name':'Adelaide Hills Council','state_territory':'SA','seed_url':'https://example.invalid/adelaide-hills','source_file':'manual-review','source_reference':'operator-documented-source','validation_status':'unvalidated'})
    rows=extract(ROOT/'data/lgas',tmp_path/'out.csv',tmp_path/'audit.csv',supplement)
    row=next(r for r in rows if r['council_id']=='sa-adelaide-hills-council')
    assert row['canonical_url']=='https://example.invalid/adelaide-hills'
    assert row['validation_status']=='unvalidated'
    assert 'SA councils list and map | LGA South Australia.html' in row['source_file'] and 'manual-review' in row['source_file']

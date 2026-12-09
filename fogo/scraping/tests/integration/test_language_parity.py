"""Parent-owned cross-language acceptance checks; all HTTP/PDF data is synthetic."""
import csv
import io
import json
import subprocess
import sys
import threading
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

import pytest
from pypdf import PdfWriter
from pypdf.generic import DecodedStreamObject, DictionaryObject, NameObject

ROOT = Path(__file__).resolve().parents[2]
SEED_COLUMNS = 'council_id,council_name,state_territory,lga_code,lga_code_year,seed_url,canonical_url,source_file,source_reference,active_from,active_to,predecessor_ids,successor_ids,validation_status,notes'.split(',')
MANIFEST_COLUMNS = 'document_id,council_id,council_name,state_territory,period_label,period_start_year,period_end_year,report_type,document_status,verification_status,source_page_url,discovered_url,final_url,local_path,sha256,content_type,downloaded_at,evidence,error'.split(',')
COVERAGE_COLUMNS = 'council_id,council_name,state_territory,period_end_year,report_type,status,document_ids,notes'.split(',')


def run_cli(language, *args, cwd=None):
    command = ([sys.executable, str(ROOT / 'crawl_council_reports.py')] if language == 'python'
               else ['Rscript', str(ROOT / 'crawl_council_reports.R')])
    return subprocess.run(command + [str(x) for x in args], cwd=cwd or ROOT,
                          text=True, capture_output=True, timeout=120)


def read_csv(path):
    with path.open(encoding='utf-8-sig', newline='') as stream:
        return list(csv.DictReader(stream))


def assert_ok(result):
    assert result.returncode == 0, result.stdout + result.stderr


def test_real_source_seed_identity_and_urls_match(tmp_path):
    outputs = {}
    for language in ('python', 'r'):
        output = tmp_path / language / 'seeds.csv'
        assert_ok(run_cli(language, 'seeds', '--input-dir', ROOT / 'data/lgas', '--output', output, cwd=tmp_path))
        rows = read_csv(output)
        assert len(rows) == len({row['council_id'] for row in rows})
        assert list(rows[0]) == SEED_COLUMNS
        outputs[language] = {row['council_id']: row for row in rows}
        # This real-source audit uses expanded Poppler LAYOUT extraction, not
        # raw mode: raw mode loses eight "T own of" rows and splits URL glyphs.
        # Command and original PDF SHA-256 are recorded alongside all139 rows.
        audit = json.loads((ROOT / 'reports/wa_pdf_source_audit.json').read_text())
        expected_wa = {row['council_name']: row['seed_url'] for row in audit['rows']}
        actual_wa = {row['council_name']: row['seed_url'] for row in rows if row['state_territory'] == 'WA'}
        assert actual_wa == expected_wa, (
            language, 'WA extraction must match expanded-layout source audit (139 rows); '
            'use pdftotext -layout -x -2000 -y -2000 -W 6000 -H 6000, not -raw',
            set(expected_wa) - set(actual_wa), set(actual_wa) - set(expected_wa))
    assert outputs['r'].keys() == outputs['python'].keys()
    for ident, row in outputs['python'].items():
        other = outputs['r'][ident]
        for field in ('council_name', 'state_territory', 'seed_url', 'canonical_url', 'validation_status', 'lga_code'):
            assert other[field] == row[field], (ident, field, other[field], row[field])
    for name in ('wa-shire-of-bridgetown-greenbushes', 'wa-shire-of-wyndham-east-kimberley'):
        assert name in outputs['python']


def make_pdf(pages):
    writer = PdfWriter()
    font = DictionaryObject({NameObject('/Type'): NameObject('/Font'), NameObject('/Subtype'): NameObject('/Type1'), NameObject('/BaseFont'): NameObject('/Helvetica')})
    font_ref = writer._add_object(font)
    for text in pages:
        page = writer.add_blank_page(width=612, height=792)
        stream = DecodedStreamObject()
        lines = text.splitlines()
        commands = ['BT /F1 10 Tf 40 750 Td 12 TL']
        for line in lines:
            escaped = line.replace('\\', '\\\\').replace('(', '\\(').replace(')', '\\)')
            commands.append(f'({escaped}) Tj T*')
        commands.append('ET')
        stream.set_data('\n'.join(commands).encode('ascii'))
        page[NameObject('/Contents')] = writer._add_object(stream)
        page[NameObject('/Resources')] = DictionaryObject({NameObject('/Font'): DictionaryObject({NameObject('/F1'): font_ref})})
    output = io.BytesIO()
    writer.write(output)
    return output.getvalue()


@pytest.fixture
def website():
    calls = []
    pages = ['Example Shire Council\nAnnual Report 2009-10\nFINAL\nSynthetic TEST publication.']
    pages += ['Example Shire Council\nSynthetic TEST community activities.'] * 8
    pages += ['Example Shire Council\nFinancial statements for the year ended 30 June 2010\nFINAL\nStatement of comprehensive income\n2010 2009\nRevenue 1,000 900\nExpenses 800 700\nStatement of financial position\n2010 2009\nAssets 2,000 1,800\nLiabilities 500 400\nStatement of cash flows\nReceipts 1,100 950\nPayments 850 740']
    pdf = make_pdf(pages)

    class Handler(BaseHTTPRequestHandler):
        def do_GET(self):
            calls.append(self.path)
            if self.path == '/robots.txt':
                status, mime, body = 200, 'text/plain', b'User-agent: *\nDisallow: /private\n'
            elif self.path == '/':
                status, mime, body = 200, 'text/html', b'<html><a href="/reports">Annual reports</a><a href="/private">Financial reports private</a></html>'
            elif self.path == '/reports':
                status, mime, body = 200, 'text/html', b'<a href="/download?id=2010">Annual Report 2009-10</a><a href="/copy.pdf">Annual Report copy 2009-10</a>'
            elif self.path in ('/download?id=2010', '/copy.pdf'):
                status, mime, body = 200, 'application/pdf', pdf
            elif self.path == '/sitemap.xml':
                status, mime, body = 200, 'application/xml', b'<urlset></urlset>'
            else:
                status, mime, body = 404, 'text/plain', b'not found'
            self.send_response(status)
            self.send_header('Content-Type', mime)
            self.send_header('Content-Length', str(len(body)))
            self.end_headers()
            self.wfile.write(body)

        def log_message(self, *_):
            pass

    server = ThreadingHTTPServer(('127.0.0.1', 0), Handler)
    thread = threading.Thread(target=server.serve_forever, daemon=True)
    thread.start()
    try:
        yield f'http://127.0.0.1:{server.server_port}/', calls
    finally:
        server.shutdown()
        thread.join()
        server.server_close()


def inputs(tmp_path, base, depth=6):
    seeds = tmp_path / 'seeds.csv'
    with seeds.open('w', newline='') as stream:
        writer = csv.DictWriter(stream, fieldnames=SEED_COLUMNS)
        writer.writeheader()
        writer.writerow({'council_id': 'nsw-example-shire-council', 'council_name': 'Example Shire Council',
                         'state_territory': 'NSW', 'seed_url': base, 'canonical_url': base,
                         'validation_status': 'validated', 'source_file': 'SYNTHETIC TEST', 'source_reference': 'local HTTP fixture'})
    cfg = json.loads((ROOT / 'crawler_config.json').read_text())
    cfg.update(user_agent='SyntheticAcceptanceTest/1 (test@example.invalid)', delay_seconds=0,
               backoff_seconds=0, timeout_seconds=3, max_retries=0,
               start_year=2010, end_year=2010, max_depth=depth, max_file_bytes=1000000)
    config = tmp_path / 'config.json'
    config.write_text(json.dumps(cfg))
    return seeds, config


@pytest.mark.parametrize('language', ['python', 'r'])
def test_cli_combined_late_statements_resume_and_dedup(language, tmp_path, website):
    base, calls = website
    seeds, config = inputs(tmp_path, base)
    out = tmp_path / language
    args = ('crawl', '--seeds', seeds, '--config', config, '--output-dir', out,
            '--council', 'nsw-example-shire-council', '--start-year', '2010', '--end-year', '2010')
    assert_ok(run_cli(language, *args, cwd=tmp_path))
    manifest = read_csv(out / 'report_manifest.csv')
    assert list(manifest[0]) == MANIFEST_COLUMNS
    verified = [r for r in manifest if r['verification_status'] == 'verified']
    assert {r['report_type'] for r in verified} == {'annual_report', 'financial_report'}
    assert {r['period_end_year'] for r in verified} == {'2010'}
    assert len({r['sha256'] for r in verified}) == 1
    assert len(list((out / 'reports').glob('*.pdf'))) == 1
    assert '/private' not in calls
    count = len(calls)
    assert_ok(run_cli(language, *args, cwd=tmp_path))
    assert len(calls) == count
    assert read_csv(out / 'report_manifest.csv') == manifest
    cov = read_csv(out / 'coverage.csv')
    assert list(cov[0]) == COVERAGE_COLUMNS
    assert len(cov) == 2
    assert {r['status'] for r in cov} == {'verified_combined'}


@pytest.mark.parametrize('language', ['python', 'r'])
def test_depth_cutoff_persists_across_cli_runs(language, tmp_path, website):
    base, _ = website
    seeds, config = inputs(tmp_path, base, depth=0)
    out = tmp_path / language
    args = ('crawl', '--seeds', seeds, '--config', config, '--output-dir', out,
            '--council', 'nsw-example-shire-council', '--start-year', '2010', '--end-year', '2010')
    for _ in range(2):
        assert_ok(run_cli(language, *args))
        assert {r['status'] for r in read_csv(out / 'coverage.csv')} == {'crawl_incomplete'}

"""Final parent review of state isolation and stale-report handling."""
import csv
import json
import sqlite3
from pathlib import Path

import pytest

from src.python.crawler import Fetcher, config_values, crawl, db_open
from test_language_parity import make_pdf, SEED_COLUMNS

ROOT = Path(__file__).resolve().parents[2]


def test_python_rejects_r_database_before_writing(tmp_path):
    database = tmp_path / 'crawl_state.sqlite'
    with sqlite3.connect(database) as db:
        db.execute('CREATE TABLE r_crawler_meta(owner TEXT NOT NULL)')
        db.execute("INSERT INTO r_crawler_meta VALUES('r')")
        db.execute('CREATE TABLE frontier(council_id TEXT, url TEXT)')
    original = database.read_bytes()
    with pytest.raises(ValueError, match='separate output directory'):
        db_open(tmp_path)
    assert database.read_bytes() == original


def test_placeholder_contact_is_rejected_before_network():
    with pytest.raises(ValueError, match='contact'):
        config_values(ROOT / 'crawler_config.json')


def test_refresh_to_html_does_not_keep_old_pdf_verified(tmp_path, monkeypatch):
    base = 'https://council.example/'
    seeds = tmp_path / 'seeds.csv'
    with seeds.open('w', newline='') as stream:
        writer = csv.DictWriter(stream, fieldnames=SEED_COLUMNS)
        writer.writeheader()
        writer.writerow({'council_id': 'nsw-example-shire-council', 'council_name': 'Example Shire Council',
                         'state_territory': 'NSW', 'seed_url': base, 'canonical_url': base, 'validation_status': 'validated'})
    cfg = json.loads((ROOT / 'crawler_config.json').read_text())
    cfg.update(user_agent='SyntheticFixture/1 (test@example.invalid)', max_sitemap_depth=0)
    config = tmp_path / 'config.json'
    config.write_text(json.dumps(cfg))
    phase = [0]
    document = make_pdf(['Example Shire Council\nAnnual Report 2009-10\nFINAL\nSynthetic TEST report.'])

    def follow(self, url, robots=False):
        if url == base:
            return 200, {'content-type': 'text/html'}, b'<a href="/download">Annual Report 2009-10</a>', url
        if phase[0] == 0:
            return 200, {'content-type': 'application/pdf'}, document, url
        return 200, {'content-type': 'text/html'}, b'<html>This report was withdrawn.</html>', url

    monkeypatch.setattr(Fetcher, 'follow', follow)
    output = tmp_path / 'output'
    crawl(seeds, config, output, council='nsw-example-shire-council', start_year=2010, end_year=2010)
    with (output / 'report_manifest.csv').open() as stream:
        assert any(row['verification_status'] == 'verified' for row in csv.DictReader(stream))
    phase[0] = 1
    crawl(seeds, config, output, council='nsw-example-shire-council', start_year=2010, end_year=2010, refresh=True)
    with (output / 'report_manifest.csv').open() as stream:
        assert not any(row['verification_status'] == 'verified' for row in csv.DictReader(stream))
    with (output / 'coverage.csv').open() as stream:
        assert not any(row['status'].startswith('verified') for row in csv.DictReader(stream))

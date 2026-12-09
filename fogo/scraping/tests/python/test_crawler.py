import csv
import io
import json
import sqlite3
import threading
from datetime import datetime, timedelta, timezone
from email.utils import format_datetime
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

import pytest
from pypdf import PdfWriter

from src.python.crawler import classify, crawl, coverage, config_values, Fetcher, db_open, enqueue, export, MANIFEST_COLUMNS, COVERAGE_COLUMNS
from src.python.seeds import SEED_COLUMNS


def pdf(text):
    # Real readable PDF page; text is injected as a content stream with standard font.
    writer = PdfWriter()
    page = writer.add_blank_page(width=612, height=792)
    from pypdf.generic import DecodedStreamObject, NameObject, DictionaryObject
    stream = DecodedStreamObject()
    lines=['BT /F1 12 Tf 50 740 Td 14 TL']
    for line in text.splitlines():
        lines.append('(' + line.replace('\\','\\\\').replace('(', '\\(').replace(')', '\\)') + ') Tj T*')
    stream.set_data(('\n'.join(lines)+'\nET').encode())
    page[NameObject('/Contents')] = writer._add_object(stream)
    font = DictionaryObject({NameObject('/Type'): NameObject('/Font'), NameObject('/Subtype'): NameObject('/Type1'), NameObject('/BaseFont'): NameObject('/Helvetica')})
    page[NameObject('/Resources')] = DictionaryObject({NameObject('/Font'): DictionaryObject({NameObject('/F1'): writer._add_object(font)})})
    output = io.BytesIO()
    writer.write(output)
    return output.getvalue()


def test_classification_period_status_council_and_combined():
    text='Example Shire Council Annual Report 2009-10\nFinancial statements for the year ended 30 June 2010\nStatement of comprehensive income\nRevenue 1,000 900\nStatement of financial position\nAssets 2,000 1,800'
    assert classify('Example Shire Council', 'annual report 2009-10', text)['types'] == ['annual_report', 'financial_report']
    assert classify('Example Shire Council', 'annual report 2010-11', 'Example Shire Council Annual Report 2010-11. Comparative figures 2009-10.')['year'] == 2011
    assert classify('Example Shire Council', 'draft annual report 2010', 'Example Shire Council Annual Report 2010')['status'] == 'draft'
    assert not classify('Example Shire Council', 'annual report 2010', 'Other City Council Annual Report 2010')['verified']
    assert not classify('Example Shire Council', 'annual report 2010', 'Example Shire Council Annual Report 2010. Finance and audit discussed.')['types'] == ['annual_report', 'financial_report']
    assert classify('Example Shire Council', 'annual report 2010', 'Example Shire Council Annual Report 2010. Financial statements are mentioned.')['types'] == ['annual_report']
    calendar=classify('Example Shire Council','Annual Report 2009-10','Example Shire Council Annual Report 2010')
    assert (calendar['year'],calendar['start_year'],calendar['label'])==(2010,2010,'2010')
    fiscal=classify('Example Shire Council','Annual Report 2010','Example Shire Council Annual Report 2010-11. FINAL. Comparative year ended 30 June 2010')
    assert (fiscal['year'],fiscal['start_year'],fiscal['label'],fiscal['verified'])==(2011,2010,'2010-11',True)
    conflict=classify('Example Shire Council','Annual Report 2010-11','Example Shire Council Annual Report 2010-11. Financial statements for the year ended 30 June 2012.')
    assert not conflict['verified'] and 'conflict' in conflict['evidence']
    late_conflict=classify('Example Shire Council','Annual Report 2010-11','Example Shire Council Annual Report 2010-11. '+('Community activities. '*300)+'Financial statements for the year ended 30 June 2010.')
    assert not late_conflict['verified'] and 'conflict=True' in late_conflict['evidence']
    assert not classify('Example Shire Council','Example Shire Council Annual Report 2010','Other City Council publication')['verified']
    assert not classify('Example Shire Council','Example Shire Council Financial Report 2010','Example Shire Council 2010 public notice')['verified']
    toc='Example Shire Council Annual Report 2010\nContents\nFinancial statements\nStatement of comprehensive income .... 38\nStatement of financial position .... 40\nStatement of comprehensive income .... 38'
    assert classify('Example Shire Council','annual report 2010',toc)['types']==['annual_report']
    repeated='Example Shire Council Annual Report 2010\nFinancial statements\nStatement of financial position\nAssets 2,000 1,000\nStatement of financial position\nLiabilities 500 400'
    assert classify('Example Shire Council','annual report 2010',repeated)['types']==['annual_report']


def seed_file(path, url, status='validated'):
    with path.open('w', newline='') as f:
        w = csv.DictWriter(f, fieldnames=SEED_COLUMNS); w.writeheader()
        w.writerow({'council_id':'nsw-example-shire-council', 'council_name':'Example Shire Council', 'state_territory':'NSW', 'seed_url':url, 'canonical_url':url, 'validation_status':status})


@pytest.fixture
def server():
    calls = []
    report = pdf('Example Shire Council Annual Report 2009-10\nFINAL\nFinancial statements for the year ended 30 June 2010\nStatement of comprehensive income\nRevenue 1,000 900\nExpenses 800 700\nStatement of financial position\nAssets 2,000 1,800\nLiabilities 500 400')
    class Handler(BaseHTTPRequestHandler):
        def do_GET(self):
            calls.append(self.path)
            if self.path == '/robots.txt':
                body, code, mime = b'User-agent: *\nDisallow: /blocked\n', 200, 'text/plain'
            elif self.path == '/':
                body, code, mime = b'<a href="/reports">Annual Reports</a><a href="http://example.invalid/offsite">Offsite</a><a href="/blocked">Blocked</a>', 200, 'text/html'
            elif self.path == '/reports':
                body, code, mime = b'<a href="/download?id=12">Annual Report 2009-10</a><a href="/same">Annual Report 2009-10 copy</a>', 200, 'text/html'
            elif self.path == '/two-sources':
                body, code, mime = b'<a href="/archive">Archive</a><a href="/reports">Reports</a>', 200, 'text/html'
            elif self.path == '/archive':
                body, code, mime = b'<a href="/download?id=12">Annual Report 2009-10</a>', 200, 'text/html'
            elif self.path == '/bad-pdf-entry':
                body, code, mime = b'<a href="/bad.pdf">Annual Report 2009-10</a>', 200, 'text/html'
            elif self.path == '/bad.pdf':
                body, code, mime = b'not a pdf', 200, 'application/pdf'
            elif self.path == '/ambiguous-entry':
                body, code, mime = b'<a href="/ambiguous">Annual Report</a>', 200, 'text/html'
            elif self.path == '/ambiguous':
                body, code, mime = pdf('Example Shire Council Annual Report. This publication has no reporting period.'), 200, 'application/pdf'
            elif self.path == '/calendar-entry':
                body, code, mime = b'<a href="/calendar.pdf">Annual Report 2010</a>',200,'text/html'
            elif self.path == '/calendar.pdf':
                body, code, mime = pdf('Example Shire Council Annual Report 2010\nFINAL'),200,'application/pdf'
            elif self.path == '/range-entry':
                body, code, mime = b'<a href="/range.pdf">Annual Report 2010-11</a>',200,'text/html'
            elif self.path == '/range.pdf':
                body, code, mime = pdf('Example Shire Council Annual Report 2010-11\nFINAL'),200,'application/pdf'
            elif self.path == '/scanned-entry':
                body, code, mime = b'<a href="/scanned.pdf">Annual Report 2010</a>',200,'text/html'
            elif self.path == '/scanned.pdf':
                body, code, mime = pdf(''),200,'application/pdf'
            elif self.path == '/mutable-entry':
                body, code, mime = b'<a href="/mutable.pdf">Annual Report</a>',200,'text/html'
            elif self.path == '/mutable.pdf':
                body, code, mime = report if calls.count('/mutable.pdf')==1 else pdf('Example Shire Council Annual Report 2010-11\nFINAL'),200,'application/pdf'
            elif self.path == '/offsite-entry':
                body, code, mime = b'<a href="http://example.invalid/report.pdf">Annual Report 2010</a>',200,'text/html'
            elif self.path == '/extensionless-entry':
                body, code, mime = b'<a href="/broken-download">Annual Report 2010</a>',200,'text/html'
            elif self.path == '/broken-download':
                body, code, mime = b'gone',404,'text/plain'
            elif self.path == '/sitemap-404-entry':
                body, code, mime = b'<html>No reports listed.</html>',200,'text/html'
            elif self.path == '/sitemap-index-entry':
                body, code, mime = b'<html>No report links.</html>',200,'text/html'
            elif self.path == '/sitemap-root':
                body, code, mime = b'<html><body>Archive</body></html>', 200, 'text/html'
            elif self.path == '/sitemap.xml':
                body, code, mime = (b'',404,'text/plain') if '/sitemap-404-entry' in calls else ((b'<sitemapindex><loc>http://127.0.0.1:%d/nested.xml</loc></sitemapindex>'%self.server.server_port,200,'application/xml') if '/sitemap-index-entry' in calls else (b'<urlset><url><loc>http://127.0.0.1:%d/reports</loc></url></urlset>'%self.server.server_port, 200, 'application/xml'))
            elif self.path == '/nested.xml':
                body,code,mime=b'<urlset><loc>http://127.0.0.1:%d/reports</loc></urlset>'%self.server.server_port,200,'application/xml'
            elif self.path == '/download?id=12' or self.path == '/same':
                body, code, mime = report, 200, 'application/pdf'
            elif self.path == '/redirect':
                self.send_response(302); self.send_header('Location', 'http://example.invalid/escape'); self.end_headers(); return
            elif self.path == '/retry':
                if calls.count('/retry') == 1:
                    self.send_response(429); self.send_header('Retry-After', '0'); self.end_headers(); return
                body, code, mime = b'<a href="/reports">Annual Reports</a>', 200, 'text/html'
            elif self.path in ('/retry-long','/retry-date'):
                if calls.count(self.path)==1:
                    value='120' if self.path=='/retry-long' else format_datetime(datetime.now(timezone.utc)+timedelta(seconds=130),usegmt=True)
                    self.send_response(429);self.send_header('Retry-After',value);self.end_headers();return
                body,code,mime=b'ok',200,'text/plain'
            elif self.path == '/internal-redirect':
                self.send_response(302);self.send_header('Location','/');self.end_headers();return
            elif self.path == '/flaky':
                if calls.count('/flaky') <= 3:
                    body, code, mime = b'unavailable', 503, 'text/plain'
                else:
                    body, code, mime = b'<a href="/reports">Annual Reports</a>', 200, 'text/html'
            else: body, code, mime = b'', 404, 'text/plain'
            self.send_response(code); self.send_header('Content-Type', mime); self.send_header('Content-Length', str(len(body))); self.end_headers(); self.wfile.write(body)
        def log_message(self, *a): pass
    httpd = ThreadingHTTPServer(('127.0.0.1', 0), Handler)
    thread = threading.Thread(target=httpd.serve_forever, daemon=True);thread.start()
    try: yield f'http://127.0.0.1:{httpd.server_port}/', calls
    finally: httpd.shutdown();thread.join();httpd.server_close()


def config(path, pages=8):
    path.write_text(json.dumps({'start_year':2010, 'end_year':2010, 'user_agent':'SyntheticFixtureTest/1 contact test@example.invalid', 'delay_seconds':0, 'timeout_seconds':2, 'max_retries':2, 'backoff_seconds':0, 'max_pages_per_council':pages, 'max_depth':3, 'max_file_bytes':1000000, 'max_sitemap_depth':2, 'allowed_external_hosts':[], 'require_validated_seeds':True, 'respect_robots':True}))


def no_sitemap(path):
    settings=json.loads(path.read_text());settings['max_sitemap_depth']=0;path.write_text(json.dumps(settings))


def test_local_http_persistence_dedup_scope_robots_resume_and_recovery(tmp_path, server):
    base, calls = server
    seeds, cfg, out = tmp_path/'seeds.csv', tmp_path/'cfg.json', tmp_path/'out'
    seed_file(seeds, base);config(cfg)
    crawl(seeds, cfg, out, council='nsw-example-shire-council', start_year=2010, end_year=2010)
    rows = list(csv.DictReader((out/'report_manifest.csv').open()))
    assert list(rows[0]) == MANIFEST_COLUMNS
    assert {r['report_type'] for r in rows if r['verification_status']=='verified'} == {'annual_report','financial_report'}
    assert '/blocked' not in calls and not any('example.invalid' in s for s in calls)
    assert len(list((out/'reports').glob('*.pdf'))) == 1
    first = len(calls)
    crawl(seeds, cfg, out, council='nsw-example-shire-council', start_year=2010, end_year=2010)
    assert len(calls) == first
    assert len(list(csv.DictReader((out/'report_manifest.csv').open()))) == len(rows)
    (out/rows[0]['local_path']).unlink()
    crawl(seeds, cfg, out, council='nsw-example-shire-council', start_year=2010, end_year=2010)
    assert (out/rows[0]['local_path']).exists()
    assert len(list(csv.DictReader((out/'report_manifest.csv').open()))) == len(rows)
    cov = coverage(seeds, out, 2010, 2010)
    assert list(cov[0]) == COVERAGE_COLUMNS
    assert {r['status'] for r in cov} == {'verified_combined'}


def test_budget_is_incomplete_and_no_implicit_national_run(tmp_path, server):
    base, calls = server
    seeds,cfg,out=tmp_path/'s.csv',tmp_path/'c.json',tmp_path/'out'
    seed_file(seeds,base);config(cfg, pages=1)
    with pytest.raises(ValueError, match='scope'):
        crawl(seeds,cfg,out)
    crawl(seeds,cfg,out,council='nsw-example-shire-council',start_year=2010,end_year=2010)
    assert {r['status'] for r in coverage(seeds,out,2010,2010)} == {'crawl_incomplete'}


def test_unresolved_seed_never_network_and_coverage_visible(tmp_path, server):
    base,calls=server
    seeds,cfg,out=tmp_path/'s.csv',tmp_path/'c.json',tmp_path/'out'
    seed_file(seeds,base,'needs_resolution');config(cfg)
    with pytest.raises(ValueError,match='unresolved'):
        crawl(seeds,cfg,out,council='nsw-example-shire-council')
    assert calls == []
    assert {r['status'] for r in coverage(seeds,out,2010,2010)} == {'not_crawled'}


def test_malformed_validated_seed_rejected_before_network(tmp_path,server):
    base,calls=server;seeds,cfg,out=tmp_path/'s.csv',tmp_path/'c.json',tmp_path/'out'
    seed_file(seeds,'https://T ammin.wa.gov.au','validated');config(cfg)
    with pytest.raises(ValueError,match='malformed'):
        crawl(seeds,cfg,out,council='nsw-example-shire-council')
    assert calls==[]


def test_redirect_scope_robots_retries_and_failed_resume(tmp_path, server):
    base,calls=server
    cfg=tmp_path/'c.json';config(cfg)
    for path, expected in [('/blocked','blocked_or_failed'),('/redirect','blocked_or_failed')]:
        seeds=tmp_path/(path[1:]+'.csv');out=tmp_path/(path[1:]+'-out')
        seed_file(seeds,base.rstrip('/')+path)
        crawl(seeds,cfg,out,council='nsw-example-shire-council',start_year=2010,end_year=2010)
        assert {r['status'] for r in coverage(seeds,out,2010,2010)}=={expected}
        if path=='/redirect':
            with sqlite3.connect(out/'crawl_state.sqlite') as db:
                assert db.execute('SELECT source,destination FROM redirects').fetchone()==(base+'redirect','http://example.invalid/escape')
    assert '/blocked' not in calls
    assert not any('example.invalid' in call for call in calls)
    seeds=tmp_path/'retry.csv';out=tmp_path/'retry-out'
    seed_file(seeds,base+'retry')
    crawl(seeds,cfg,out,council='nsw-example-shire-council',start_year=2010,end_year=2010)
    assert calls.count('/retry')==2
    assert {r['status'] for r in coverage(seeds,out,2010,2010)}=={'verified_combined'}
    seeds=tmp_path/'flaky.csv';out=tmp_path/'flaky-out'
    seed_file(seeds,base+'flaky')
    crawl(seeds,cfg,out,council='nsw-example-shire-council',start_year=2010,end_year=2010)
    assert calls.count('/flaky')==3
    assert {r['status'] for r in coverage(seeds,out,2010,2010)}=={'blocked_or_failed'}
    crawl(seeds,cfg,out,council='nsw-example-shire-council',start_year=2010,end_year=2010,retry_failed=True)
    assert calls.count('/flaky')==4
    assert {r['status'] for r in coverage(seeds,out,2010,2010)}=={'verified_combined'}


def test_sitemap_discovery_on_empty_entry_page(tmp_path, server):
    base,calls=server
    seeds,cfg,out=tmp_path/'s.csv',tmp_path/'c.json',tmp_path/'out'
    seed_file(seeds,base+'sitemap-root');config(cfg)
    crawl(seeds,cfg,out,council='nsw-example-shire-council',start_year=2010,end_year=2010)
    assert '/sitemap.xml' in calls
    assert {r['status'] for r in coverage(seeds,out,2010,2010)}=={'verified_combined'}


def test_same_document_link_preserves_both_source_pages(tmp_path,server):
    base,calls=server
    seeds,cfg,out=tmp_path/'s.csv',tmp_path/'c.json',tmp_path/'out'
    seed_file(seeds,base+'two-sources');config(cfg)
    crawl(seeds,cfg,out,council='nsw-example-shire-council',start_year=2010,end_year=2010)
    rows=list(csv.DictReader((out/'report_manifest.csv').open()))
    source_urls={r['source_page_url'] for r in rows if r['discovered_url']==base+'download?id=12'}
    assert source_urls=={base+'archive',base+'reports'}


def test_invalid_pdf_is_download_failed_candidate_not_verified(tmp_path,server):
    base,calls=server
    seeds,cfg,out=tmp_path/'s.csv',tmp_path/'c.json',tmp_path/'out'
    seed_file(seeds,base+'bad-pdf-entry');config(cfg)
    settings=json.loads(cfg.read_text());settings['max_sitemap_depth']=0;cfg.write_text(json.dumps(settings))
    crawl(seeds,cfg,out,council='nsw-example-shire-council',start_year=2010,end_year=2010)
    rows=list(csv.DictReader((out/'report_manifest.csv').open()))
    assert any(r['discovered_url']==base+'bad.pdf' and r['verification_status']=='download_failed' for r in rows)
    assert not any(r['verification_status']=='verified' for r in rows)


def test_depth_cutoff_is_incomplete_not_not_found(tmp_path,server):
    base,calls=server
    seeds,cfg,out=tmp_path/'s.csv',tmp_path/'c.json',tmp_path/'out'
    seed_file(seeds,base);config(cfg)
    settings=json.loads(cfg.read_text());settings['max_depth']=0;cfg.write_text(json.dumps(settings))
    crawl(seeds,cfg,out,council='nsw-example-shire-council',start_year=2010,end_year=2010)
    assert {r['status'] for r in coverage(seeds,out,2010,2010)}=={'crawl_incomplete'}
    crawl(seeds,cfg,out,council='nsw-example-shire-council',start_year=2010,end_year=2010)
    assert {r['status'] for r in coverage(seeds,out,2010,2010)}=={'crawl_incomplete'}


def test_unknown_year_candidate_prevents_false_not_found(tmp_path,server):
    base,calls=server
    seeds,cfg,out=tmp_path/'s.csv',tmp_path/'c.json',tmp_path/'out'
    seed_file(seeds,base+'ambiguous-entry');config(cfg)
    settings=json.loads(cfg.read_text());settings['max_sitemap_depth']=0;cfg.write_text(json.dumps(settings))
    crawl(seeds,cfg,out,council='nsw-example-shire-council',start_year=2010,end_year=2010)
    rows=list(csv.DictReader((out/'report_manifest.csv').open()))
    assert any(r['period_end_year']=='' and r['verification_status']=='needs_review' for r in rows)
    statuses={r['report_type']:r['status'] for r in coverage(seeds,out,2010,2010)}
    assert statuses['annual_report']=='crawl_incomplete'


def test_calendar_label_not_synthesized(tmp_path,server):
    base,_=server; seeds,cfg,out=tmp_path/'s.csv',tmp_path/'c.json',tmp_path/'out'
    seed_file(seeds,base+'calendar-entry');config(cfg);no_sitemap(cfg)
    crawl(seeds,cfg,out,council='nsw-example-shire-council',start_year=2010,end_year=2010)
    row=next(r for r in csv.DictReader((out/'report_manifest.csv').open()) if r['report_type']=='annual_report')
    assert (row['period_label'],row['period_start_year'],row['period_end_year'])==('2010','2010','2010')


def test_out_of_range_document_keeps_blob_and_range_change_no_http(tmp_path,server):
    base,calls=server; seeds,cfg,out=tmp_path/'s.csv',tmp_path/'c.json',tmp_path/'out'
    seed_file(seeds,base+'range-entry');config(cfg);no_sitemap(cfg)
    crawl(seeds,cfg,out,council='nsw-example-shire-council',start_year=2010,end_year=2010)
    row=next(csv.DictReader((out/'report_manifest.csv').open()))
    assert row['period_label']=='2010-11' and row['period_start_year']=='2010'
    assert row['local_path'] and (out/row['local_path']).exists() and row['verification_status']=='verified'
    count=len(calls)
    crawl(seeds,cfg,out,council='nsw-example-shire-council',start_year=2011,end_year=2011)
    assert len(calls)==count
    assert {r['status'] for r in coverage(seeds,out,2011,2011) if r['report_type']=='annual_report'}=={'verified_standalone'}


def test_scanned_pdf_kept_for_review(tmp_path,server):
    base,_=server; seeds,cfg,out=tmp_path/'s.csv',tmp_path/'c.json',tmp_path/'out'
    seed_file(seeds,base+'scanned-entry');config(cfg);no_sitemap(cfg)
    crawl(seeds,cfg,out,council='nsw-example-shire-council',start_year=2010,end_year=2010)
    row=next(csv.DictReader((out/'review_queue.csv').open()))
    assert row['local_path'] and row['sha256'] and (out/row['local_path']).exists()
    assert row['verification_status']=='needs_review'


def test_refresh_replaces_stale_report_year_and_type(tmp_path,server):
    base,_=server; seeds,cfg,out=tmp_path/'s.csv',tmp_path/'c.json',tmp_path/'out'
    seed_file(seeds,base+'mutable-entry');config(cfg);no_sitemap(cfg)
    crawl(seeds,cfg,out,council='nsw-example-shire-council',start_year=2010,end_year=2011)
    assert {r['report_type'] for r in csv.DictReader((out/'report_manifest.csv').open())}=={'annual_report','financial_report'}
    crawl(seeds,cfg,out,council='nsw-example-shire-council',start_year=2010,end_year=2011,refresh=True)
    rows=[r for r in csv.DictReader((out/'report_manifest.csv').open()) if r['discovered_url']==base+'mutable.pdf']
    assert {r['report_type'] for r in rows}=={'annual_report'}
    assert {r['period_end_year'] for r in rows}=={'2011'}


def test_missing_optional_sitemap_is_not_failure(tmp_path,server):
    base,_=server;seeds,cfg,out=tmp_path/'s.csv',tmp_path/'c.json',tmp_path/'out'
    seed_file(seeds,base+'sitemap-404-entry');config(cfg)
    crawl(seeds,cfg,out,council='nsw-example-shire-council',start_year=2010,end_year=2010)
    assert {r['status'] for r in coverage(seeds,out,2010,2010)}=={'not_found'}


def test_out_of_scope_report_candidate_never_looks_like_not_found(tmp_path,server):
    base,calls=server;seeds,cfg,out=tmp_path/'s.csv',tmp_path/'c.json',tmp_path/'out'
    seed_file(seeds,base+'offsite-entry');config(cfg);no_sitemap(cfg)
    crawl(seeds,cfg,out,council='nsw-example-shire-council',start_year=2010,end_year=2010)
    assert not any('example.invalid' in call for call in calls)
    assert any('example.invalid' in r['discovered_url'] for r in csv.DictReader((out/'review_queue.csv').open()))
    assert {r['status'] for r in coverage(seeds,out,2010,2010) if r['report_type']=='annual_report'}!={'not_found'}


def test_extensionless_failed_report_has_manifest_provenance(tmp_path,server):
    base,_=server;seeds,cfg,out=tmp_path/'s.csv',tmp_path/'c.json',tmp_path/'out'
    seed_file(seeds,base+'extensionless-entry');config(cfg);no_sitemap(cfg)
    crawl(seeds,cfg,out,council='nsw-example-shire-council',start_year=2010,end_year=2010)
    assert any(r['discovered_url']==base+'broken-download' and r['verification_status']=='download_failed' for r in csv.DictReader((out/'report_manifest.csv').open()))


@pytest.mark.parametrize('suffix',('retry-long','retry-date'))
def test_retry_after_never_shortened(tmp_path,server,monkeypatch,suffix):
    base,calls=server;cfg=tmp_path/'c.json';config(cfg)
    settings=config_values(cfg);settings['respect_robots']=False;settings['max_retries']=1
    sleeps=[]
    monkeypatch.setattr('src.python.crawler.time.sleep',sleeps.append)
    fetch=Fetcher(settings,base)
    try:assert fetch.follow(base+suffix)[0]==200
    finally:fetch.close()
    assert calls.count('/'+suffix)==2
    assert max(sleeps)>=119


@pytest.mark.parametrize('key,value', [('max_retries',-1),('delay_seconds',-2),('timeout_seconds',0),('max_file_bytes','big'),('respect_robots','yes'),('allowed_external_hosts','example.org'),('start_year',True),('end_year',2009)])
def test_malformed_config_rejected(tmp_path,key,value):
    path=tmp_path/'cfg.json';config(path)
    settings=json.loads(path.read_text());settings[key]=value;path.write_text(json.dumps(settings))
    with pytest.raises(ValueError,match='configuration'):
        config_values(path)


def test_sitemap_depth_cutoff_persists(tmp_path,server):
    base,calls=server;seeds,cfg,out=tmp_path/'s.csv',tmp_path/'c.json',tmp_path/'out'
    seed_file(seeds,base+'sitemap-index-entry');config(cfg)
    settings=json.loads(cfg.read_text());settings['max_sitemap_depth']=1;cfg.write_text(json.dumps(settings))
    for _ in range(2):
        crawl(seeds,cfg,out,council='nsw-example-shire-council',start_year=2010,end_year=2010)
        assert {r['status'] for r in coverage(seeds,out,2010,2010)}=={'crawl_incomplete'}
    assert '/nested.xml' not in calls


def test_manifest_ids_stable_when_earlier_provenance_added(tmp_path,server):
    base,_=server;seeds,cfg,out=tmp_path/'s.csv',tmp_path/'c.json',tmp_path/'out'
    seed_file(seeds,base);config(cfg)
    crawl(seeds,cfg,out,council='nsw-example-shire-council',start_year=2010,end_year=2010)
    before={(r['source_page_url'],r['discovered_url'],r['report_type']):r['document_id'] for r in csv.DictReader((out/'report_manifest.csv').open())}
    db=db_open(out)
    try:
        enqueue(db,'nsw-example-shire-council',base+'download?id=12',base+'aardvark','Annual Report 2009-10',2)
        export(db,out,list(csv.DictReader(seeds.open())))
    finally:db.close()
    after={(r['source_page_url'],r['discovered_url'],r['report_type']):r['document_id'] for r in csv.DictReader((out/'report_manifest.csv').open())}
    assert all(after[key]==value for key,value in before.items())
    assert all(set(r['document_ids'].split(';')) <= set(after.values()) for r in coverage(seeds,out,2010,2010))


def test_coverage_hashes_shared_blob_once(tmp_path,server,monkeypatch):
    base,_=server;seeds,cfg,out=tmp_path/'s.csv',tmp_path/'c.json',tmp_path/'out'
    seed_file(seeds,base);config(cfg)
    crawl(seeds,cfg,out,council='nsw-example-shire-council',start_year=2010,end_year=2010)
    original=Path.read_bytes;reads=[]
    def tracked(path):
        if path.suffix=='.pdf':reads.append(str(path))
        return original(path)
    monkeypatch.setattr(Path,'read_bytes',tracked)
    coverage(seeds,out,2010,2011)
    assert len(reads)==1

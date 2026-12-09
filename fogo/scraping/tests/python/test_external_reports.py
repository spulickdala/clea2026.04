"""Synthetic cross-host report fixtures; no live council requests."""
import csv
import json
import sqlite3
import threading
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

import pytest

from src.python import crawler
from test_crawler import config, pdf, seed_file


def settings(path, **extra):
    config(path)
    cfg = json.loads(path.read_text())
    cfg.update(max_sitemap_depth=0, allow_external_report_downloads=True)
    cfg.update(extra)
    path.write_text(json.dumps(cfg))
    return cfg


def test_external_settings_defaults_and_validation(tmp_path):
    path = tmp_path/'cfg.json'
    config(path)
    cfg = crawler.config_values(path)
    assert cfg['allow_external_report_downloads'] is False
    assert cfg['max_external_document_depth'] == 2
    assert cfg['max_external_documents_per_council'] == 100
    assert cfg['max_external_download_bytes_per_council'] == 524288000
    for key, value in [('allow_external_report_downloads', 1), ('max_external_document_depth', -1),
                       ('max_external_documents_per_council', True),
                       ('max_external_download_bytes_per_council', 0)]:
        settings(path, **{key: value})
        with pytest.raises(ValueError, match='configuration'):
            crawler.config_values(path)


@pytest.mark.parametrize('url', ['http://127.0.0.1/a.pdf', 'http://[::1]/a.pdf',
    'http://10.0.0.1/a.pdf', 'http://169.254.169.254/a.pdf', 'http://192.0.2.1/a.pdf',
    'http://0.0.0.0/a.pdf', 'http://user:pass@example.com/a.pdf', 'file:///a.pdf',
    'http://localhost/a.pdf', 'http://foo.local/a.pdf'])
def test_public_destination_rejects_ssrf(url):
    with pytest.raises(ValueError):
        crawler.public_destination(url)


def test_dns_mixed_answers_fail_closed_and_transport_pins(monkeypatch):
    import socket
    from httpcore._backends.sync import SyncBackend
    def answers(host, port, **kwargs):
        return [(socket.AF_INET, socket.SOCK_STREAM, 6, '', (ip, port)) for ip in ['8.8.8.8', '127.0.0.1']]
    monkeypatch.setattr(socket, 'getaddrinfo', answers)
    with pytest.raises(ValueError, match='public'):
        crawler.public_destination('https://reports.example/a.pdf')
    monkeypatch.setattr(socket, 'getaddrinfo', lambda host, port, **kwargs:
        [(socket.AF_INET, socket.SOCK_STREAM, 6, '', ('8.8.8.8', port))])
    calls = []
    monkeypatch.setattr(SyncBackend, 'connect_tcp', lambda self, host, port, **kw: calls.append((host, port)))
    crawler.PublicNetworkBackend().connect_tcp('reports.example', 443)
    assert calls == [('8.8.8.8', 443)]


@pytest.fixture
def external_server(monkeypatch):
    calls=[]
    report=pdf('Example Shire Council Annual Report 2009-10\nFINAL\nSynthetic TEST report')
    class Handler(BaseHTTPRequestHandler):
        def do_GET(self):
            host=self.headers['Host'].split(':')[0];calls.append((host,self.path))
            external=f'http://documents.example:{self.server.server_port}'
            if self.path=='/robots.txt':body,mime=b'User-agent: *\nDisallow: /blocked.pdf\n','text/plain'
            elif host=='council.example' and self.path=='/':
                body=f'<a href="{external}/DocumentViewer?id=1">Annual Report 2009-10</a><a href="{external}/news">Publications news</a>'.encode();mime='text/html'
            elif self.path.startswith('/DocumentViewer'):
                body=b'<html><iframe src="/RecordURI?id=2"></iframe><a href="/archive">Archive reports</a><script src="/script"></script></html>';mime='text/html'
            elif self.path.startswith('/RecordURI'):
                body=b'<html><object data="/document.pdf"></object><a href="/news">News</a></html>';mime='text/html'
            elif self.path=='/document.pdf':body,mime=report,'application/pdf'
            elif self.path=='/opaque-entry':
                body=f'<a href="{external}/opaque-viewer">Annual Report 2009-10</a>'.encode();mime='text/html'
            elif self.path=='/opaque-viewer':
                body=b'<iframe src="/opaque?id=2"></iframe><a href="/news">News</a>';mime='text/html'
            elif self.path=='/opaque?id=2':body,mime=report,'application/pdf'
            elif self.path=='/generic-entry':
                body=f'<a href="{external}/document.pdf">Read this publication</a>'.encode();mime='text/html'
            elif self.path=='/blocked-entry':
                body=f'<a href="{external}/blocked.pdf">Annual Report</a>'.encode();mime='text/html'
            elif self.path=='/xml-entry':
                body=f'<a href="{external}/download.xml">Annual Report</a>'.encode();mime='text/html'
            elif self.path=='/download.xml':
                body=f'<urlset><loc>{external}/document.pdf</loc></urlset>'.encode();mime='application/xml'
            elif self.path=='/attack-entry':
                body=b'<a href="http://localhost/report.pdf">Annual Report</a><a href="http://169.254.169.254/report.pdf">Financial Report</a>';mime='text/html'
            elif self.path=='/private-redirect':
                self.send_response(302);self.send_header('Location','http://127.0.0.1/private.pdf');self.end_headers();return
            elif self.path=='/public-redirect':
                self.send_response(302);self.send_header('Location',external+'/document.pdf');self.end_headers();return
            else:body,mime=b'not found','text/plain'
            self.send_response(200);self.send_header('Content-Type',mime);self.send_header('Content-Length',str(len(body)));self.end_headers();self.wfile.write(body)
        def log_message(self,*args):pass
    httpd=ThreadingHTTPServer(('127.0.0.1',0),Handler)
    thread=threading.Thread(target=httpd.serve_forever,daemon=True);thread.start()
    # The only private-address bypass is explicit, process-local fixture injection.
    monkeypatch.setattr(crawler,'public_addresses',lambda host,port:['127.0.0.1'] if host in ('council.example','documents.example') else (_ for _ in ()).throw(ValueError('Non-public fixture destination')))
    try:yield f'http://council.example:{httpd.server_port}/',calls,report
    finally:httpd.shutdown();thread.join();httpd.server_close()


def test_external_viewer_pdf_is_downloaded_without_general_external_crawl(tmp_path,external_server):
    base,calls,_=external_server
    seeds,cfg,out=tmp_path/'seeds.csv',tmp_path/'cfg.json',tmp_path/'out'
    seed_file(seeds,base);settings(cfg)
    crawler.crawl(seeds,cfg,out,council='nsw-example-shire-council')
    rows=list(csv.DictReader((out/'report_manifest.csv').open()))
    assert any(r['verification_status']=='verified' and r['discovered_url'].endswith('/document.pdf') for r in rows)
    assert ('documents.example','/robots.txt') in calls
    assert not any(path in ('/news','/archive','/script') for host,path in calls)
    with sqlite3.connect(out/'crawl_state.sqlite') as db:
        assert db.execute('SELECT source FROM provenance WHERE url LIKE "%/document.pdf"').fetchone()[0].endswith('/RecordURI?id=2')
    before=list(calls)
    crawler.crawl(seeds,cfg,out,council='nsw-example-shire-council')
    assert calls==before


@pytest.mark.parametrize('limits,expected', [({'max_external_documents_per_council':1},'document count'),
    ({'max_external_download_bytes_per_council':80},'byte budget'),
    ({'max_external_document_depth':0},'depth limit')])
def test_external_caps_persist_across_resume(tmp_path,external_server,limits,expected):
    base,calls,_=external_server
    seeds,cfg,out=tmp_path/'seeds.csv',tmp_path/'cfg.json',tmp_path/'out'
    seed_file(seeds,base);settings(cfg,**limits)
    crawler.crawl(seeds,cfg,out,council='nsw-example-shire-council')
    assert ('documents.example','/document.pdf') not in calls
    with sqlite3.connect(out/'crawl_state.sqlite') as db:
        assert expected in ' '.join(row[0] for row in db.execute('SELECT reason FROM cutoffs'))
        assert db.execute('SELECT state FROM runs').fetchone()[0]=='incomplete'
        if 'max_external_documents_per_council' in limits:
            assert db.execute('SELECT documents FROM external_usage').fetchone()[0]==1
        if 'max_external_download_bytes_per_council' in limits:
            assert db.execute('SELECT bytes FROM external_usage').fetchone()[0]<=80
    count=sum(host=='documents.example' for host,path in calls)
    crawler.crawl(seeds,cfg,out,council='nsw-example-shire-council',retry_failed=True)
    if expected!='depth limit':assert sum(host=='documents.example' for host,path in calls)==count


def test_enabling_mode_revisits_only_incomplete_excluded_parent_once(tmp_path,external_server,monkeypatch):
    base,calls,_=external_server
    seeds,cfg,out=tmp_path/'seeds.csv',tmp_path/'cfg.json',tmp_path/'out'
    seed_file(seeds,base);settings(cfg,allow_external_report_downloads=False)
    # Old crawler state: complete source page, known excluded report and cutoff.
    db=crawler.db_open(out)
    ident='nsw-example-shire-council'
    external=base.replace('council.example','documents.example')+'DocumentViewer?id=1'
    crawler.enqueue(db,ident,base,base,'Seed',0)
    crawler.enqueue(db,ident,base+'unrelated',base,'Old unrelated report page',1)
    db.execute("UPDATE frontier SET status='done'")
    db.execute("INSERT INTO runs VALUES(?,'incomplete',2,'excluded report host')",(ident,))
    crawler.record_failure(db,{'council_id':ident,'council_name':'Example Shire Council'},
        dict(url=external,title='Annual Report 2009-10',source=base),'Report link outside approved hosts',verification='needs_review')
    db.execute('INSERT INTO cutoffs VALUES(?,?,?)',(ident,external,'excluded report host'));db.commit();db.close()
    settings(cfg)
    crawler.crawl(seeds,cfg,out,council=ident)
    assert ('council.example','/') in calls
    assert ('council.example','/unrelated') not in calls
    assert any(r['verification_status']=='verified' for r in csv.DictReader((out/'report_manifest.csv').open()))
    with sqlite3.connect(out/'crawl_state.sqlite') as db:
        assert db.execute("SELECT count(*) FROM cutoffs WHERE reason='excluded report host'").fetchone()[0]==0
    count=len(calls)
    crawler.crawl(seeds,cfg,out,council=ident)
    assert len(calls)==count


def test_private_links_have_failure_evidence_without_requests(tmp_path,external_server):
    base,calls,_=external_server
    seeds,cfg,out=tmp_path/'seeds.csv',tmp_path/'cfg.json',tmp_path/'out'
    seed_file(seeds,base+'attack-entry');settings(cfg)
    crawler.crawl(seeds,cfg,out,council='nsw-example-shire-council')
    rows=list(csv.DictReader((out/'report_manifest.csv').open()))
    assert {r['discovered_url'] for r in rows}=={'http://localhost/report.pdf','http://169.254.169.254/report.pdf'}
    assert all(r['error'] and r['verification_status']=='download_failed' for r in rows)
    assert not any(path.endswith('/report.pdf') for host,path in calls)


def test_redirects_check_every_hop_and_keep_evidence(tmp_path,external_server):
    base,calls,report=external_server
    cfg=tmp_path/'cfg.json';settings(cfg)
    fetch=crawler.Fetcher(crawler.config_values(cfg),base)
    fetch.document_mode=True
    try:
        assert fetch.follow(base+'public-redirect')[2]==report
        assert fetch.redirects[-1][1].endswith('/document.pdf')
        with pytest.raises(ValueError,match='Non-public'):
            fetch.follow(base+'private-redirect')
        assert fetch.redirects[-1][1]=='http://127.0.0.1/private.pdf'
        assert not any(path=='/private.pdf' for host,path in calls)
        fetch.document_mode=False
        with pytest.raises(ValueError,match='Out-of-scope'):
            fetch.follow(base+'public-redirect')
    finally:fetch.close()


@pytest.mark.parametrize('entry,verified', [('generic-entry',True),('blocked-entry',False)])
def test_generic_pdf_labels_and_external_robots(tmp_path,external_server,entry,verified):
    base,calls,_=external_server
    seeds,cfg,out=tmp_path/'seeds.csv',tmp_path/'cfg.json',tmp_path/'out'
    seed_file(seeds,base+entry);settings(cfg)
    crawler.crawl(seeds,cfg,out,council='nsw-example-shire-council')
    rows=list(csv.DictReader((out/'report_manifest.csv').open()))
    assert any(r['verification_status']=='verified' for r in rows)==verified
    assert rows
    if not verified:
        assert 'Robots' in rows[0]['error']
        assert not any(path=='/blocked.pdf' for host,path in calls)


def test_external_xml_is_not_a_sitemap_crawl_escape(tmp_path,external_server):
    base,calls,_=external_server
    seeds,cfg,out=tmp_path/'seeds.csv',tmp_path/'cfg.json',tmp_path/'out'
    seed_file(seeds,base+'xml-entry');settings(cfg)
    crawler.crawl(seeds,cfg,out,council='nsw-example-shire-council')
    assert not any(path=='/document.pdf' for host,path in calls)
    rows=list(csv.DictReader((out/'report_manifest.csv').open()))
    assert rows and all('Unsupported' in r['error'] for r in rows)


def test_external_embedded_pdf_need_not_have_document_url_hint(tmp_path,external_server):
    base,calls,_=external_server
    seeds,cfg,out=tmp_path/'seeds.csv',tmp_path/'cfg.json',tmp_path/'out'
    seed_file(seeds,base+'opaque-entry');settings(cfg)
    crawler.crawl(seeds,cfg,out,council='nsw-example-shire-council')
    rows=list(csv.DictReader((out/'report_manifest.csv').open()))
    assert any(r['discovered_url'].endswith('/opaque?id=2') and r['local_path'] for r in rows)
    assert ('documents.example','/news') not in calls

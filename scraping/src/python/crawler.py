"""Bounded, resumable single-writer council crawler."""
import csv
import hashlib
import io
import ipaddress
import json
import math
import os
import re
import sqlite3
import socket
import time
from contextlib import contextmanager
from datetime import date, datetime, timezone
from email.utils import parsedate_to_datetime
from pathlib import Path
from urllib.parse import urljoin, urlsplit, urlunsplit
from urllib.robotparser import RobotFileParser

import fcntl
import httpx
from httpcore._backends.sync import SyncBackend
from bs4 import BeautifulSoup
from pypdf import PdfReader

from .seeds import SEED_COLUMNS, canonical

MANIFEST_COLUMNS = 'document_id,council_id,council_name,state_territory,period_label,period_start_year,period_end_year,report_type,document_status,verification_status,source_page_url,discovered_url,final_url,local_path,sha256,content_type,downloaded_at,evidence,error'.split(',')
COVERAGE_COLUMNS = 'council_id,council_name,state_territory,period_end_year,report_type,status,document_ids,notes'.split(',')
DOC_HINT = re.compile(r'annual.{0,20}report|financial.{0,20}(statement|report)|statement.{0,20}financial', re.I)
PAGE_HINT = re.compile(r'annual|financial|publication|governance|archive|report|documents|sitemap|next|page=', re.I)
DOWNLOAD_HINT = re.compile(r'\.pdf(?:$|[?#])|(?:download|documentviewer|recorduri|(?:^|[/=?&])documents?(?:[/=?&.]|$))',re.I)


def report_link(url,title=''):
    return bool(DOC_HINT.search(title+' '+url) or download_link(url))


def download_link(url):
    p=urlsplit(url)
    return bool(DOWNLOAD_HINT.search(p.path+'?'+p.query))


def public_addresses(host, port):
    """Validate *all* answers. Tests replace this seam, never production config."""
    host=host.lower().rstrip('.')
    if host in ('localhost','localhost.localdomain') or host.endswith(('.localhost','.local','.internal','.lan')):
        raise ValueError('Non-public destination: '+host)
    try:answers=socket.getaddrinfo(host,port,type=socket.SOCK_STREAM)
    except OSError as exc:raise ValueError('Public DNS resolution failed: '+host) from exc
    addresses=list(dict.fromkeys(answer[4][0] for answer in answers))
    if not addresses:raise ValueError('No public DNS answers: '+host)
    for address in addresses:
        ip=ipaddress.ip_address(address)
        if not ip.is_global or ip.is_multicast or ip.is_reserved or ip.is_loopback or ip.is_link_local or ip.is_unspecified or getattr(ip,'ipv4_mapped',None):
            raise ValueError('Non-public destination address: '+address)
    return addresses


def public_destination(url):
    p=urlsplit(url)
    if p.scheme not in ('http','https') or not p.hostname or p.username is not None or p.password is not None:
        raise ValueError('Invalid public HTTP destination: '+url)
    if any(ord(c)<33 for c in url) or '\\' in url:raise ValueError('Invalid public URL: '+url)
    return public_addresses(p.hostname,p.port or (443 if p.scheme=='https' else 80))


class PublicNetworkBackend(SyncBackend):
    """Keep original HTTP Host/TLS SNI, connect only to validated numeric IP."""
    def connect_tcp(self,host,port,timeout=None,local_address=None,socket_options=None):
        addresses=public_addresses(host,port)
        return super().connect_tcp(addresses[0],port,timeout=timeout,
                                   local_address=local_address,socket_options=socket_options)


class ExternalBudgetExceeded(ValueError):
    pass


class ExternalBudget:
    """Conservative cumulative resource accounting, including failed bodies."""
    def __init__(self,cfg,db=None,council=None):
        self.cfg=cfg;self.db=db;self.council=council;self.documents=0;self.bytes=0
        if db is not None:
            db.execute('INSERT OR IGNORE INTO external_usage VALUES(?,0,0)',(council,));db.commit()
            row=db.execute('SELECT documents,bytes FROM external_usage WHERE council=?',(council,)).fetchone()
            self.documents,self.bytes=row

    def charge(self,documents=0,size=0,check=False):
        if self.documents+documents>self.cfg.get('max_external_documents_per_council',100):
            raise ExternalBudgetExceeded('External document count limit exceeded')
        limit=self.cfg.get('max_external_download_bytes_per_council',524288000)
        if self.bytes>=limit:raise ExternalBudgetExceeded('External byte budget exceeded')
        if check:return limit-self.bytes
        exceeded=self.bytes+size>limit
        self.documents+=documents;self.bytes=min(limit,self.bytes+size)
        if self.db is not None:
            self.db.execute('UPDATE external_usage SET documents=?,bytes=? WHERE council=?',(self.documents,self.bytes,self.council));self.db.commit()
        if exceeded:raise ExternalBudgetExceeded('External byte budget exceeded')
        return limit-self.bytes


def norm(text):
    return re.sub(r'[^a-z0-9]+', ' ', text.casefold()).strip()


def classify(council, title, text):
    front = text[:2500]
    fy = re.search(r'(?:annual\s+report|financial\s+(?:report|statements?))\s*(?:for\s+)?(20\d{2})\s*[-–/]\s*(\d{2}|20\d{2})\b', front, re.I)
    if not fy:
        fy = re.search(r'(?<!\d)(20\d{2})\s*[-–/]\s*(\d{2}|20\d{2})(?!\d)', front[:800])
    year_ended = re.search(r'(?:year|period)\s+ended\s+(?:(?:30|31)\s+\w+\s+)?(20\d{2})', text, re.I)
    calendar = re.search(r'(?:annual\s+report|financial\s+(?:report|statements?))\s*(20\d{2})(?!\d|\s*[-–/]\s*\d)', front, re.I)
    conflict=False;start_year=None;label=''
    if fy:
        start_year=int(fy[1]);last=fy[2]
        year=int(last) if len(last)==4 else int(str(start_year)[:2]+last)
        if year<start_year:year+=100
        label=f'{start_year}-{last}'
        if year_ended and int(year_ended[1])!=year:
            context=text[max(0,year_ended.start()-40):year_ended.start()].lower()
            conflict=not bool(re.search(r'comparative|previous|prior',context))
        if year-start_year not in (0,1):
            conflict=True
    elif calendar:
        year=start_year=int(calendar[1]);label=calendar[1]
    elif year_ended:
        year=int(year_ended[1]);label=year_ended.group().strip()
    else:
        # URL/link metadata is only a review hint, never primary PDF evidence.
        hint=re.search(r'(?<!\d)(20\d{2})\s*[-–/]\s*(\d{2}|20\d{2})(?!\d)',title)
        if hint:
            start_year=int(hint[1]);year=int(hint[2]) if len(hint[2])==4 else int(hint[1][:2]+hint[2]);label=hint.group()
        else:
            hint=re.search(r'(?<!\d)(20\d{2})(?!\d)',title)
            year=int(hint[1]) if hint else None;label=hint[1] if hint else ''
    pdf_annual=bool(re.search(r'\bannual\s+report\b',front,re.I))
    pdf_financial=bool(re.search(r'\bfinancial\s+(?:statements?|report)\b',text,re.I))
    headings={}
    pattern=r'statement of comprehensive income|statement of financial position|statement of cash flows?|cash flow statement|balance sheet|income statement'
    for match in re.finditer(pattern,text,re.I):
        following=text[match.end():match.end()+350].splitlines()
        numeric=any(re.search(r'\b(?:revenue|expenses?|assets?|liabilities|receipts?|payments?|equity|income|cash)\b[^\n]{0,80}\b\d[\d,]*(?:\s+\d[\d,]*)?',line,re.I)
                    and not re.search(r'\.{3,}',line) for line in following[:8])
        if numeric:
            heading=norm(match.group())
            category='cash_flow' if 'cash' in heading else 'position' if heading in ('balance sheet','statement of financial position') else 'income'
            headings[category]=True
    substantive=len(headings)>=2
    annual=pdf_annual or (not pdf_financial and bool(re.search(r'\bannual\s+report\b',title,re.I)))
    financial=pdf_financial or bool(re.search(r'\bfinancial\s+(?:statements?|report)\b',title,re.I))
    types=(['annual_report'] if annual else [])+(['financial_report'] if financial and (not annual or substantive) else [])
    status = 'draft' if re.search(r'\bdraft\b', title + ' ' + front[:450], re.I) else 'revised' if re.search(r'\brevised\b', front[:450], re.I) else 'final' if re.search(r'\bfinal\b', front[:450], re.I) else 'unknown'
    name = norm(council)
    variants = {name, norm(re.sub(r'\b(city|shire|town|rural city|regional|district) of\s+', '', council, flags=re.I))}
    variants = {v for v in variants if len(v)>8}
    evidence = norm(front[:1500])
    match = any(v in evidence for v in variants)
    mismatch = bool(re.search(r'\b(?:city|shire|town) of [a-z ]+|[a-z ]+ council\b', front[:400], re.I)) and not match
    pdf_period=bool(fy or year_ended or calendar)
    approved=status in ('final','revised') and bool(re.search(r'\bfinal\b',front[:1400],re.I))
    verified=bool(match and pdf_period and year and types and approved and not mismatch and not conflict and (pdf_annual or (pdf_financial and substantive)))
    return dict(year=year,start_year=start_year,label=label,types=types or ['unknown'],status=status,verified=verified,
                evidence=f'council_match={match}; mismatch={mismatch}; pdf_period={pdf_period}; primary_year={year}; conflict={conflict}; distinct_numeric_statements={len(headings)}; title={title[:180]}')


def read_seeds(path):
    with Path(path).open(encoding='utf-8-sig', newline='') as f:
        reader = csv.DictReader(f)
        if reader.fieldnames != SEED_COLUMNS: raise ValueError('Seed CSV schema mismatch')
        rows = list(reader)
    if len({r['council_id'] for r in rows}) != len(rows): raise ValueError('Duplicate council IDs')
    return rows


def write_csv(path, columns, rows):
    path.parent.mkdir(parents=True, exist_ok=True)
    with path.open('w', encoding='utf-8', newline='') as f:
        writer=csv.DictWriter(f, fieldnames=columns);writer.writeheader();writer.writerows(rows)


def config_values(path, user_agent=None):
    config=json.loads(Path(path).read_text())
    if not isinstance(config,dict):raise ValueError('Invalid crawler configuration object')
    defaults={'allow_seed_redirects':False, 'allow_external_report_downloads':False, 'max_external_document_depth':2,
              'max_external_documents_per_council':100, 'max_external_download_bytes_per_council':524288000}
    for key,value in defaults.items():config.setdefault(key,value)
    for key in ('allow_seed_redirects','allow_external_report_downloads'):
        if type(config[key]) is not bool:raise ValueError('Invalid crawler configuration: '+key)
    for key in ('max_external_document_depth','max_external_documents_per_council','max_external_download_bytes_per_council'):
        if type(config[key]) is not int or config[key] < (0 if key=='max_external_document_depth' else 1):raise ValueError('Invalid crawler configuration: '+key)
    if user_agent is not None:config['user_agent']=user_agent
    required = ['start_year','end_year','user_agent','delay_seconds','timeout_seconds','max_retries','backoff_seconds','max_pages_per_council','max_depth','max_file_bytes','max_sitemap_depth','allowed_external_hosts','require_validated_seeds','respect_robots']
    if any(key not in config for key in required): raise ValueError('Incomplete crawler configuration')
    positive=('start_year','max_pages_per_council','max_file_bytes')
    nonnegative=('max_retries','max_depth','max_sitemap_depth')
    for key in positive+nonnegative:
        if type(config[key]) is not int or config[key] < (1 if key in positive else 0):raise ValueError('Invalid crawler configuration: '+key)
    if config['start_year']<1900 or config['start_year']>2100:raise ValueError('Invalid crawler configuration: start_year')
    if config['end_year'] is not None and (type(config['end_year']) is not int or not config['start_year']<=config['end_year']<=2100):raise ValueError('Invalid crawler configuration: end_year')
    for key in ('delay_seconds','timeout_seconds','backoff_seconds'):
        value=config[key]
        if type(value) not in (int,float) or not math.isfinite(value) or value<(0 if key!='timeout_seconds' else 1e-12):raise ValueError('Invalid crawler configuration: '+key)
    if not isinstance(config['user_agent'],str) or not config['user_agent'].strip():raise ValueError('Invalid crawler configuration: user_agent')
    if 'configure a contact' in config['user_agent'].lower():raise ValueError('Set a real research contact in user_agent before network validation or crawling')
    if any(type(config[key]) is not bool for key in ('require_validated_seeds','respect_robots')):raise ValueError('Invalid crawler configuration: boolean')
    hosts=config['allowed_external_hosts']
    if not isinstance(hosts,list) or any(not isinstance(host,str) or not host or not re.fullmatch(r'[A-Za-z0-9.-]+',host) for host in hosts):raise ValueError('Invalid crawler configuration: allowed_external_hosts')
    return config


def db_open(out):
    out.mkdir(parents=True,exist_ok=True)
    db=sqlite3.connect(out/'crawl_state.sqlite',timeout=0.1)
    db.row_factory=sqlite3.Row
    tables={row['name'] for row in db.execute("SELECT name FROM sqlite_master WHERE type='table'")}
    if tables and ('reports' not in tables or 'r_crawler_meta' in tables):
        db.close()
        raise ValueError('Existing state is not a Python crawler database; use a separate output directory')
    db.executescript('''
      CREATE TABLE IF NOT EXISTS frontier(council TEXT, url TEXT, source TEXT, title TEXT, depth INTEGER, status TEXT DEFAULT 'pending', attempts INTEGER DEFAULT 0, error TEXT DEFAULT '', final_url TEXT DEFAULT '', PRIMARY KEY(council,url));
      CREATE TABLE IF NOT EXISTS reports(document_id TEXT PRIMARY KEY, council TEXT, year INTEGER, type TEXT, status TEXT, verification TEXT, source TEXT, url TEXT, final_url TEXT, path TEXT, sha TEXT, mime TEXT, downloaded TEXT, evidence TEXT, error TEXT);
      CREATE TABLE IF NOT EXISTS runs(council TEXT PRIMARY KEY, state TEXT, pages INTEGER DEFAULT 0, errors TEXT DEFAULT '');
      CREATE TABLE IF NOT EXISTS redirects(council TEXT, source TEXT, destination TEXT, status INTEGER);
      CREATE TABLE IF NOT EXISTS blobs(sha TEXT PRIMARY KEY, path TEXT);
      CREATE TABLE IF NOT EXISTS provenance(council TEXT, url TEXT, source TEXT, title TEXT, PRIMARY KEY(council,url,source));
      CREATE TABLE IF NOT EXISTS report_facts(document_id TEXT PRIMARY KEY, period_label TEXT, start_year INTEGER);
      CREATE TABLE IF NOT EXISTS cutoffs(council TEXT, url TEXT, reason TEXT, PRIMARY KEY(council,url,reason));
      CREATE TABLE IF NOT EXISTS external_usage(council TEXT PRIMARY KEY, documents INTEGER DEFAULT 0, bytes INTEGER DEFAULT 0);
      CREATE TABLE IF NOT EXISTS external_parent_rescans(council TEXT, url TEXT, PRIMARY KEY(council,url));
    ''')
    if 'document_depth' not in {r['name'] for r in db.execute('PRAGMA table_info(frontier)')}:
        db.execute('ALTER TABLE frontier ADD COLUMN document_depth INTEGER DEFAULT -1')
    db.commit()
    return db


@contextmanager
def writer_lock(out):
    out.mkdir(parents=True,exist_ok=True)
    with (out/'.python-crawler.lock').open('w') as lock:
        try: fcntl.flock(lock,fcntl.LOCK_EX|fcntl.LOCK_NB)
        except BlockingIOError as exc: raise RuntimeError('Another crawler is writing this output directory') from exc
        yield
        fcntl.flock(lock,fcntl.LOCK_UN)


class Fetcher:
    def __init__(self, cfg, seed, *, seed_validation=False):
        self.cfg=cfg; self.seed=seed; self.origin=urlsplit(seed).netloc.lower()
        # Seed-only permission must never leak into ordinary crawl scope.
        self.seed_redirects=seed_validation and cfg.get('allow_seed_redirects',False)
        self.public_network=self.seed_redirects or cfg.get('allow_external_report_downloads',False)
        self.external=set(cfg['allowed_external_hosts'])
        transport=httpx.HTTPTransport(trust_env=False)
        if self.public_network:
            # httpx 0.28/httpcore 1.x: replace only TCP dialing; Host and TLS
            # certificate verification still use the original URL hostname.
            transport._pool._network_backend=PublicNetworkBackend()
        self.client=httpx.Client(transport=transport, follow_redirects=False, timeout=cfg['timeout_seconds'], headers={'User-Agent':cfg['user_agent']}, trust_env=False)
        self.robots={};self.last={};self.request_count=0;self.redirects=[]
        self.document_mode=False
        self.external_budget=ExternalBudget(cfg)

    def allowed(self,url):
        p=urlsplit(url)
        return p.scheme in ('http','https') and bool(p.hostname) and not (p.username or p.password) and (p.netloc.lower()==self.origin or p.hostname.lower() in self.external)

    def permitted(self,url):
        if self.allowed(url):return True
        if not (self.seed_redirects or (self.cfg.get('allow_external_report_downloads',False) and self.document_mode)):return False
        p=urlsplit(url)
        return p.scheme in ('http','https') and bool(p.hostname) and p.username is None and p.password is None

    def request(self,url,robots=False):
        if not self.permitted(url): raise ValueError('Out-of-scope URL: '+url)
        if self.public_network:public_destination(url)
        external=self.cfg.get('allow_external_report_downloads',False) and urlsplit(url).netloc.lower()!=self.origin
        if external:self.external_budget.charge(documents=0 if robots else 1,check=True)
        if self.cfg['respect_robots'] and not robots and not self.robots_ok(url): raise PermissionError('Robots disallow or unavailable: '+url)
        for attempt in range(self.cfg['max_retries']+1):
            if external:self.external_budget.charge(documents=0 if robots else 1)
            host=urlsplit(url).netloc
            delay=self.cfg['delay_seconds']-(time.monotonic()-self.last.get(host, -1e9))
            if delay>0: time.sleep(delay)
            self.last[host]=time.monotonic();self.request_count+=1
            try:
                with self.client.stream('GET',url) as response:
                    if response.status_code in (429,500,502,503,504) and attempt < self.cfg['max_retries']:
                        value=response.headers.get('Retry-After','')
                        try: wait=float(value)
                        except ValueError:
                            try: wait=max(0,(parsedate_to_datetime(value)-datetime.now(timezone.utc)).total_seconds())
                            except (TypeError,ValueError):wait=0
                        time.sleep(max(wait,self.cfg['backoff_seconds']*2**attempt));continue
                    length=0;chunks=[]
                    chunk_size=min(65536,self.external_budget.charge(check=True)+1) if external else 65536
                    for chunk in response.iter_bytes(chunk_size=chunk_size):
                        if external:self.external_budget.charge(size=len(chunk))
                        length+=len(chunk)
                        if length>self.cfg['max_file_bytes']: raise ValueError('Response byte budget exceeded')
                        chunks.append(chunk)
                    return response.status_code,dict(response.headers),b''.join(chunks)
            except httpx.RequestError:
                if attempt==self.cfg['max_retries']:raise
                time.sleep(self.cfg['backoff_seconds']*2**attempt)
        raise RuntimeError('Retry exhausted')

    def robots_ok(self,url):
        p=urlsplit(url);origin=f'{p.scheme}://{p.netloc}'
        if origin not in self.robots:
            robot_url=origin+'/robots.txt'
            try:
                status, headers, body, final=self.follow(robot_url,robots=True)
                if status==404: self.robots[origin]=None
                elif status==200:
                    parser=RobotFileParser();parser.parse(body.decode('utf-8',errors='replace').splitlines());self.robots[origin]=parser
                else:self.robots[origin]=False
            except ExternalBudgetExceeded:raise
            except (httpx.RequestError,ValueError,PermissionError):self.robots[origin]=False
        parser=self.robots[origin]
        return parser is None or (parser is not False and parser.can_fetch(self.cfg['user_agent'],url))

    def follow(self,url,robots=False):
        for hop in range(6):
            status,headers,body=self.request(url,robots=robots)
            if status not in (301,302,303,307,308): return status,headers,body,url
            next_url=urljoin(url,headers.get('location',''))
            self.redirects.append((url,next_url,status))
            if not self.permitted(next_url): raise ValueError('Out-of-scope redirect: '+next_url)
            if self.public_network:public_destination(next_url)
            if not robots and self.cfg['respect_robots'] and not self.robots_ok(next_url): raise PermissionError('Redirect robots disallow: '+next_url)
            url=next_url
        raise ValueError('Redirect limit exceeded')

    def close(self):self.client.close()


def enqueue(db,council,url,source,title,depth,document_depth=-1):
    url=canonical(url)
    if url:
        db.execute('INSERT OR IGNORE INTO frontier(council,url,source,title,depth,document_depth) VALUES(?,?,?,?,?,?)',(council,url,source,title,depth,document_depth))
        db.execute('INSERT OR IGNORE INTO provenance(council,url,source,title) VALUES(?,?,?,?)',(council,url,source,title))
        db.commit()


def enqueue_document(db,seed,url,source,title,depth,document_depth):
    ident=seed['council_id']
    if not canonical(url):
        db.execute('INSERT OR IGNORE INTO provenance VALUES(?,?,?,?)',(ident,url,source,title))
        record_failure(db,seed,dict(url=url,source=source,title=title),'Invalid public report destination')
        db.execute('INSERT OR IGNORE INTO cutoffs VALUES(?,?,?)',(ident,url,'invalid report destination'))
        return
    enqueue(db,ident,url,source,title,depth,document_depth)
    db.execute("DELETE FROM cutoffs WHERE council=? AND url=? AND reason='excluded report host'",(ident,url))


def record_pdf(db,out,seed,item,final,mime,body,start,end):
    info=classify(seed['council_name'],item['title']+' '+item['url'],'')
    try:
        reader=PdfReader(io.BytesIO(body),strict=True)
        if not reader.pages: raise ValueError('Empty PDF')
        # Exhaust bounded readable input rather than truncating at front matter.
        text='\n'.join((p.extract_text() or '') for p in reader.pages[:500])
        info=classify(seed['council_name'], item['title']+' '+item['url'], text)
        error='PDF exceeds 500-page classification bound' if len(reader.pages)>500 else '' if text.strip() else 'Unreadable or scanned PDF; OCR not run'
    except Exception as exc:
        error=str(exc)
    sha=hashlib.sha256(body).hexdigest()
    relative='reports/'+sha+'.pdf'
    target=out/relative;target.parent.mkdir(exist_ok=True)
    if not target.exists() or hashlib.sha256(target.read_bytes()).hexdigest()!=sha:
        temp=target.with_suffix('.tmp');temp.write_bytes(body);os.replace(temp,target)
    db.execute('INSERT OR IGNORE INTO blobs(sha,path) VALUES(?,?)',(sha,relative))
    db.execute('DELETE FROM report_facts WHERE document_id IN (SELECT document_id FROM reports WHERE council=? AND url=?)',(seed['council_id'],item['url']))
    db.execute('DELETE FROM reports WHERE council=? AND url=?',(seed['council_id'],item['url']))
    year=info['year']
    for kind in info['types']:
        ident=hashlib.sha256((seed['council_id']+'\0'+item['url']+'\0'+kind).encode()).hexdigest()[:24]
        verification='verified' if info['verified'] and not error else 'needs_review'
        db.execute('INSERT OR REPLACE INTO reports VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)',(
            ident,seed['council_id'],year,kind,info['status'],verification,item['source'],item['url'],final,
            relative,sha,mime,datetime.now(timezone.utc).isoformat(),info['evidence'],error))
        db.execute('INSERT OR REPLACE INTO report_facts VALUES(?,?,?)',(ident,info['label'],info['start_year']))
    db.commit()


def record_failure(db,seed,item,error,verification='download_failed'):
    info=classify(seed['council_name'],item['title']+' '+item['url'],'')
    db.execute('DELETE FROM report_facts WHERE document_id IN (SELECT document_id FROM reports WHERE council=? AND url=?)',(seed['council_id'],item['url']))
    db.execute('DELETE FROM reports WHERE council=? AND url=?',(seed['council_id'],item['url']))
    for kind in info['types']:
        ident=hashlib.sha256((seed['council_id']+'\0'+item['url']+'\0'+kind).encode()).hexdigest()[:24]
        db.execute('INSERT OR REPLACE INTO reports VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)',(
            ident,seed['council_id'],info['year'],kind,'unknown',verification,item['source'],item['url'],'','','','','',info['evidence'],str(error)))
        db.execute('INSERT OR REPLACE INTO report_facts VALUES(?,?,?)',(ident,info['label'],info['start_year']))
    db.commit()


def export(db,out,seeds):
    byid={r['council_id']:r for r in seeds}
    rows=[]
    for r in db.execute('SELECT * FROM reports ORDER BY council,year,type,document_id'):
        seed=byid.get(r['council'])
        if not seed:continue
        sources=[p['source'] for p in db.execute('SELECT source FROM provenance WHERE council=? AND url=? ORDER BY source',(r['council'],r['url']))] or [r['source']]
        facts=db.execute('SELECT * FROM report_facts WHERE document_id=?',(r['document_id'],)).fetchone()
        for source in sources:
            docid=hashlib.sha256((r['document_id']+'\0'+source).encode()).hexdigest()[:24]
            rows.append(dict(zip(MANIFEST_COLUMNS,[docid,r['council'],seed['council_name'],seed['state_territory'],facts['period_label'] if facts else '',facts['start_year'] if facts and facts['start_year'] is not None else '',r['year'] or '',r['type'],r['status'],r['verification'],source,r['url'],r['final_url'],r['path'],r['sha'],r['mime'],r['downloaded'],r['evidence'],r['error']])))
    write_csv(out/'report_manifest.csv',MANIFEST_COLUMNS,rows)
    write_csv(out/'review_queue.csv',MANIFEST_COLUMNS,[r for r in rows if r['verification_status']!='verified'])


def crawl(seeds_path, config_path, output_dir, *, council=None, limit=None, all_councils=False, max_pages=None, start_year=None, end_year=None, retry_failed=False, refresh=False):
    if not council and not limit and not all_councils:raise ValueError('Explicit scope required: --council, --limit or --all')
    seeds=read_seeds(seeds_path);cfg=config_values(config_path)
    start=start_year if start_year is not None else cfg['start_year']
    end=end_year if end_year is not None else cfg['end_year'] or date.today().year
    if start>end:raise ValueError('Invalid year range')
    if council and not any(r['council_id']==council for r in seeds):raise ValueError('Unknown council ID')
    chosen=[r for r in seeds if not council or r['council_id']==council]
    if limit:chosen=chosen[:limit]
    if any(not r['seed_url'] or r['validation_status']=='needs_resolution' for r in chosen):raise ValueError('Selected seed unresolved; resolve directory details first')
    if any(not canonical(r['seed_url']) or (r['canonical_url'] and not canonical(r['canonical_url'])) for r in chosen):raise ValueError('Selected seed has malformed URL')
    if cfg['require_validated_seeds'] and any(r['validation_status']!='validated' for r in chosen):raise ValueError('Selected seed not validated')
    out=Path(output_dir)
    with writer_lock(out):
        db=db_open(out)
        try:
            for seed in chosen:
                ident=seed['council_id'];base=seed['canonical_url'] or seed['seed_url']
                fetch=Fetcher(cfg,base)
                fetch.external_budget=ExternalBudget(cfg,db,ident)
                try:
                    db.execute('INSERT OR IGNORE INTO runs(council,state) VALUES(?,?)',(ident,'incomplete'))
                    if refresh:
                        db.execute("UPDATE frontier SET status='pending' WHERE council=?",(ident,))
                        db.execute('DELETE FROM cutoffs WHERE council=?',(ident,))
                    elif retry_failed:db.execute("UPDATE frontier SET status='pending' WHERE council=? AND status='failed'",(ident,))
                    if cfg['allow_external_report_downloads'] and not refresh:
                        # Only old, demonstrably incomplete excluded-report parents.
                        # Persist the rescan marker so resumes cannot blanket refresh.
                        parents=db.execute("""SELECT DISTINCT f.url FROM frontier f
                            JOIN reports r ON r.council=f.council AND (r.source=f.url OR r.source=f.final_url)
                            JOIN cutoffs c ON c.council=r.council AND c.url=r.url AND c.reason='excluded report host'
                            JOIN runs ON runs.council=f.council AND runs.state='incomplete'
                            LEFT JOIN external_parent_rescans x ON x.council=f.council AND x.url=f.url
                            WHERE f.council=? AND f.status='done' AND x.url IS NULL
                            ORDER BY f.url LIMIT ?""",(ident,min(max_pages or cfg['max_pages_per_council'],100))).fetchall()
                        for parent in parents:
                            if fetch.allowed(parent['url']):
                                db.execute("UPDATE frontier SET status='pending' WHERE council=? AND url=?",(ident,parent['url']))
                                db.execute('INSERT OR IGNORE INTO external_parent_rescans VALUES(?,?)',(ident,parent['url']))
                    for r in db.execute('SELECT url,path,sha FROM reports WHERE council=? AND path!=""',(ident,)).fetchall():
                        path=out/r['path']
                        if not path.exists() or hashlib.sha256(path.read_bytes()).hexdigest()!=r['sha']:
                            db.execute("UPDATE frontier SET status='pending' WHERE council=? AND url=?",(ident,r['url']))
                    db.commit()
                    enqueue(db,ident,base,base,'Seed',0)
                    pages=0;cutoff=False;budget=max_pages or cfg['max_pages_per_council']
                    while pages<budget:
                        row=db.execute("SELECT * FROM frontier WHERE council=? AND status='pending' ORDER BY depth, CASE WHEN lower(title) LIKE '%annual%' OR lower(title) LIKE '%financial%' THEN 0 ELSE 1 END,url LIMIT 1",(ident,)).fetchone()
                        if row is None:break
                        item=dict(row);url=item['url']
                        try:
                            external_mode=cfg['allow_external_report_downloads'] and (item['document_depth']>=0 or report_link(url,item['title']))
                            fetch.document_mode=external_mode
                            if not fetch.permitted(url):raise ValueError('Out-of-scope link')
                            if fetch.request_count>=budget*10:raise ValueError('Request budget exceeded')
                            status,headers,body,final=fetch.follow(url)
                            db.execute('UPDATE frontier SET attempts=attempts+1,final_url=? WHERE council=? AND url=?',(final,ident,url))
                            if status==404 and item['title']=='sitemap' and urlsplit(url).path.endswith('/sitemap.xml'):
                                db.execute("UPDATE frontier SET status='done',error='' WHERE council=? AND url=?",(ident,url))
                                db.commit()
                                continue
                            if status!=200:raise ValueError('HTTP '+str(status))
                            # A refreshed endpoint can stop being a PDF. Its old
                            # verified associations must not survive that change.
                            db.execute('DELETE FROM report_facts WHERE document_id IN (SELECT document_id FROM reports WHERE council=? AND url=?)',(ident,url))
                            db.execute('DELETE FROM reports WHERE council=? AND url=?',(ident,url))
                            mime=headers.get('content-type','').split(';')[0].lower()
                            is_pdf=body.lstrip().startswith(b'%PDF-')
                            if is_pdf:
                                record_pdf(db,out,seed,item,final,mime,body,start,end)
                            elif 'pdf' in mime or urlsplit(url).path.lower().endswith('.pdf'):
                                raise ValueError('PDF endpoint returned non-PDF content')
                            elif 'html' in mime or body.lstrip().lower().startswith((b'<!doctype html',b'<html')):
                                pages+=1
                                soup=BeautifulSoup(body,'html.parser')
                                document_depth=item['document_depth']
                                if document_depth<0 and not fetch.allowed(final):document_depth=0
                                if document_depth>=0:
                                    children=[]
                                    for node in soup.select('a[href],iframe[src],embed[src],object[data]'):
                                        dest=urljoin(final,node.get('href') or node.get('src') or node.get('data'))
                                        if node.name in ('iframe','embed','object') or report_link(dest,node.get_text(' ',strip=True)):
                                            children.append(dest)
                                    if document_depth<cfg['max_external_document_depth']:
                                        for dest in dict.fromkeys(children):
                                            enqueue_document(db,seed,dest,final,item['title'],item['depth']+1,document_depth+1)
                                    elif children:
                                        db.execute('INSERT OR IGNORE INTO cutoffs VALUES(?,?,?)',(ident,url,'external document depth limit'))
                                    if not children:
                                        record_failure(db,seed,item,'External viewer has no supported PDF/download/document links',verification='needs_review')
                                elif item['depth']<cfg['max_depth']:
                                    if item['depth']==0 and cfg['max_sitemap_depth']>0:
                                        enqueue(db,ident,urljoin(final,'/sitemap.xml'),final,'sitemap',1)
                                    for a in soup.select('a[href]'):
                                        href=a['href'];next_url=urljoin(final,href)
                                        title=a.get_text(' ',strip=True) or a.get('title','')
                                        candidate=report_link(next_url,title)
                                        if candidate and not fetch.allowed(next_url) and cfg['allow_external_report_downloads']:
                                            enqueue_document(db,seed,next_url,final,title,item['depth']+1,0)
                                        elif candidate and not fetch.allowed(next_url):
                                            record_failure(db,seed,dict(url=next_url,title=title,source=final),'Report link outside approved hosts',verification='needs_review')
                                            db.execute('INSERT OR IGNORE INTO cutoffs VALUES(?,?,?)',(ident,next_url,'excluded report host'))
                                        elif fetch.allowed(next_url) and (candidate or PAGE_HINT.search(title+' '+next_url)):
                                            enqueue(db,ident,next_url,final,title,item['depth']+1)
                                    for a in soup.select('link[rel="sitemap"][href]'):
                                        dest=urljoin(final,a['href'])
                                        if fetch.allowed(dest):enqueue(db,ident,dest,final,'sitemap',item['depth']+1)
                                elif any(PAGE_HINT.search(a.get_text(' ',strip=True)+' '+a.get('href','')) for a in soup.select('a[href]')):
                                    db.execute('INSERT OR IGNORE INTO cutoffs VALUES(?,?,?)',(ident,url,'page depth limit'))
                            elif ('xml' in mime or urlsplit(url).path.endswith('.xml')) and item['document_depth']<0 and fetch.allowed(final):
                                locs=re.findall(r'<loc>\s*([^<]+)',body.decode(errors='replace'),re.I)
                                if item['depth']<min(cfg['max_depth'],cfg['max_sitemap_depth']):
                                    for loc in locs[:1000]:
                                        if fetch.allowed(loc) and (PAGE_HINT.search(loc) or loc.endswith('.xml')):enqueue(db,ident,loc,final,'sitemap',item['depth']+1)
                                        elif report_link(loc) and cfg['allow_external_report_downloads']:
                                            enqueue_document(db,seed,loc,final,'sitemap',item['depth']+1,0)
                                        elif report_link(loc):
                                            record_failure(db,seed,dict(url=loc,title='sitemap',source=final),'Report link outside approved hosts',verification='needs_review')
                                            db.execute('INSERT OR IGNORE INTO cutoffs VALUES(?,?,?)',(ident,loc,'excluded report host'))
                                    if len(locs)>1000:db.execute('INSERT OR IGNORE INTO cutoffs VALUES(?,?,?)',(ident,url,'sitemap entry limit'))
                                elif locs:db.execute('INSERT OR IGNORE INTO cutoffs VALUES(?,?,?)',(ident,url,'sitemap depth limit'))
                            elif report_link(url,item['title']):
                                ident_doc=hashlib.sha256((ident+'\0'+url+'\0unknown').encode()).hexdigest()[:24]
                                db.execute('INSERT OR REPLACE INTO reports VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)',(ident_doc,ident,None,'unknown','unknown','needs_review',item['source'],url,final,'','',mime,'',item['title'],'Unsupported document format'))
                            db.execute("UPDATE frontier SET status='done',error='' WHERE council=? AND url=?",(ident,url))
                        except Exception as exc:
                            if isinstance(exc,ExternalBudgetExceeded):
                                db.execute('INSERT OR IGNORE INTO cutoffs VALUES(?,?,?)',(ident,url,str(exc)))
                            if item['document_depth']>=0 or report_link(url,item['title']):
                                record_failure(db,seed,item,exc)
                            db.execute("UPDATE frontier SET status='failed',attempts=attempts+1,error=? WHERE council=? AND url=?",(str(exc),ident,url))
                        for source,destination,code in fetch.redirects:
                            db.execute('INSERT INTO redirects VALUES(?,?,?,?)',(ident,source,destination,code))
                        fetch.redirects.clear()
                        db.commit()
                    pending=db.execute("SELECT count(*) FROM frontier WHERE council=? AND status='pending'",(ident,)).fetchone()[0]
                    failed=db.execute("SELECT count(*) FROM frontier WHERE council=? AND status='failed'",(ident,)).fetchone()[0]
                    cutoff_count=db.execute('SELECT count(*) FROM cutoffs WHERE council=?',(ident,)).fetchone()[0]
                    state='incomplete' if pending or cutoff_count else 'failed' if failed else 'complete'
                    db.execute('UPDATE runs SET state=?,pages=pages+?,errors=? WHERE council=?',(state,pages,f'{failed} failed pages; {cutoff_count} truncated or excluded links',ident));db.commit()
                finally:fetch.close()
            export(db,out,seeds)
            coverage(seeds_path,out,start,end,db=db)
        finally:db.close()


def coverage(seeds_path, output_dir, start_year=2010, end_year=None, db=None):
    seeds=read_seeds(seeds_path);out=Path(output_dir);end=end_year or date.today().year
    if start_year>end:raise ValueError('Invalid year range')
    own=db is None
    if own:db=db_open(out)
    try:
        rows=[];checked_blobs={}
        def blob_ok(report):
            if not report['path'] or not report['sha']:return False
            key=(report['path'],report['sha'])
            if key not in checked_blobs:
                path=out/report['path']
                checked_blobs[key]=path.exists() and hashlib.sha256(path.read_bytes()).hexdigest()==report['sha']
            return checked_blobs[key]
        for s in seeds:
            ident=s['council_id'];run=db.execute('SELECT * FROM runs WHERE council=?',(ident,)).fetchone()
            reports=db.execute('SELECT * FROM reports WHERE council=?',(ident,)).fetchall()
            unknown_types={r['type'] for r in reports if r['year'] is None}
            combined={}
            for report in reports:
                if report['verification']=='verified' and report['sha']:
                    combined.setdefault((report['sha'],report['year']),set()).add(report['type'])
            for year in range(start_year,end+1):
                for kind in ('annual_report','financial_report'):
                    docs=[r for r in reports if r['year']==year and r['type']==kind]
                    unknown=kind in unknown_types or 'unknown' in unknown_types
                    good=[r for r in docs if r['verification']=='verified' and r['status']!='draft' and blob_ok(r)]
                    review=[r for r in docs if r not in good]
                    if s['active_from'] and year<int(s['active_from'][:4]) or s['active_to'] and year>int(s['active_to'][:4]):status='not_applicable'
                    elif good:
                        types=combined.get((good[0]['sha'],year),set())
                        status='verified_combined' if len(types)>1 else 'verified_standalone'
                    elif review:status='needs_review'
                    elif not run:status='not_crawled'
                    elif unknown:status='crawl_incomplete'
                    elif run['state']=='incomplete':status='crawl_incomplete'
                    elif run['state']=='failed':status='blocked_or_failed'
                    else:status='not_found'
                    notes='Seed unresolved; directory details or malformed URLs require manual resolution' if s['validation_status']=='needs_resolution' else (run['errors'] if run and run['state']!='complete' else '')
                    associations=[hashlib.sha256((r['document_id']+'\0'+r['source']).encode()).hexdigest()[:24] for r in good or review]
                    rows.append(dict(zip(COVERAGE_COLUMNS,[ident,s['council_name'],s['state_territory'],year,kind,status,';'.join(associations),notes])))
        write_csv(out/'coverage.csv',COVERAGE_COLUMNS,rows)
        return rows
    finally:
        if own:db.close()

import csv
import subprocess
import sys
from pathlib import Path

from test_crawler import config, seed_file, server

ROOT=Path(__file__).resolve().parents[2]
CLI=ROOT/'crawl_council_reports.py'


def run(*args):
    return subprocess.run([sys.executable,str(CLI),*map(str,args)],cwd=ROOT/'data',capture_output=True,text=True)


def test_cli_seeds_local_and_crawl_requires_scope(tmp_path):
    output=tmp_path/'s.csv'
    result=run('seeds','--input-dir','data/lgas','--output',output)
    assert result.returncode==0,result.stderr
    assert (tmp_path/'seed_extraction_audit.csv').exists()
    assert len(list(csv.DictReader(output.open())))>100
    result=run('crawl','--seeds',output,'--output-dir',tmp_path/'out')
    assert result.returncode!=0 and 'scope' in result.stderr


def test_cli_validation_is_opt_in_and_unresolved_not_promoted(tmp_path):
    seed=tmp_path/'s.csv';seed_file(seed,'https://www.lga.sa.gov.au/sa-councils/councils-listing/example','needs_resolution')
    cfg=tmp_path/'config.json';config(cfg)
    result=run('validate-seeds','--seeds',seed,'--output',tmp_path/'validated.csv','--limit','1','--config',cfg)
    assert result.returncode==0,result.stderr
    rows=list(csv.DictReader((tmp_path/'validated.csv').open()))
    assert rows[0]['validation_status']=='needs_resolution'


def test_cli_help_and_invalid_arguments():
    assert run('--help').returncode==0
    assert run('seeds','--nonsense').returncode!=0


def test_cli_crawl_local_fixture_and_rerun(tmp_path,server):
    base,calls=server
    seed,cfg,out=tmp_path/'seed.csv',tmp_path/'config.json',tmp_path/'out'
    seed_file(seed,base);config(cfg)
    command=('crawl','--seeds',seed,'--config',cfg,'--output-dir',out,'--council','nsw-example-shire-council','--start-year','2010','--end-year','2010')
    first=run(*command)
    assert first.returncode==0,first.stderr
    assert (out/'crawl_state.sqlite').exists()
    assert any(r['verification_status']=='verified' for r in csv.DictReader((out/'report_manifest.csv').open()))
    count=len(calls)
    second=run(*command)
    assert second.returncode==0,second.stderr
    assert len(calls)==count
    cov=run('coverage','--seeds',seed,'--output-dir',out,'--start-year','2010','--end-year','2010')
    assert cov.returncode==0,cov.stderr
    assert {r['status'] for r in csv.DictReader((out/'coverage.csv').open())}=={'verified_combined'}


def test_validate_seeds_local_200_and_out_of_scope_redirect(tmp_path,server):
    base,calls=server
    cfg=tmp_path/'config.json';config(cfg)
    for suffix,expected in [('', 'validated'),('redirect','failed'),('internal-redirect','validated')]:
        seeds=tmp_path/((suffix or 'root')+'-seeds.csv')
        seed_file(seeds,base+suffix,'unvalidated')
        output=tmp_path/((suffix or 'root')+'-result.csv')
        result=run('validate-seeds','--seeds',seeds,'--output',output,'--limit','1','--config',cfg)
        assert result.returncode==0,result.stderr
        row=list(csv.DictReader(output.open()))[0]
        assert row['validation_status']==expected
        if suffix=='internal-redirect':
            assert row['seed_url']==base+'internal-redirect' and row['canonical_url']==base
            again=run('validate-seeds','--seeds',output,'--output',output,'--limit','1','--config',cfg)
            assert again.returncode==0,again.stderr
            assert list(csv.DictReader(output.open()))[0]['canonical_url']==base
    assert '/robots.txt' in calls

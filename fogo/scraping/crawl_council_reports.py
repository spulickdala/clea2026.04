#!/usr/bin/env python3
"""Offline seed compilation and explicitly scoped report crawling."""
import argparse
import sys
from pathlib import Path
from urllib.parse import urlsplit

ROOT=Path(__file__).resolve().parent
from src.python.seeds import extract, SEED_COLUMNS, canonical
from src.python.crawler import crawl, coverage, read_seeds, write_csv, config_values, Fetcher


def path(value):
    p=Path(value).expanduser()
    return p if p.is_absolute() else ROOT/p


def parser():
    p=argparse.ArgumentParser(description=__doc__)
    sub=p.add_subparsers(dest='command',required=True)
    seeds=sub.add_parser('seeds',help='Compile only local supplied sources')
    seeds.add_argument('--input-dir',default='data/lgas');seeds.add_argument('--output',default='data/lgas/council_seeds.csv');seeds.add_argument('--supplement')
    validate=sub.add_parser('validate-seeds',help='Opt-in HTTP validation of an existing registry')
    validate.add_argument('--seeds',required=True);validate.add_argument('--output',required=True);validate.add_argument('--limit',type=int)
    validate.add_argument('--config',default='crawler_config.json');validate.add_argument('--user-agent')
    cr=sub.add_parser('crawl',help='Explicitly scoped bounded crawler')
    cr.add_argument('--seeds',default='data/lgas/council_seeds.csv');cr.add_argument('--config',default='crawler_config.json');cr.add_argument('--output-dir',required=True)
    cr.add_argument('--council');cr.add_argument('--limit',type=int);cr.add_argument('--all',action='store_true');cr.add_argument('--max-pages',type=int)
    cr.add_argument('--start-year',type=int);cr.add_argument('--end-year',type=int);cr.add_argument('--retry-failed',action='store_true');cr.add_argument('--refresh',action='store_true')
    cov=sub.add_parser('coverage',help='Emit conservative coverage from stored state')
    cov.add_argument('--seeds',default='data/lgas/council_seeds.csv');cov.add_argument('--output-dir',required=True);cov.add_argument('--start-year',type=int,default=2010);cov.add_argument('--end-year',type=int)
    return p


def main(argv=None):
    args=parser().parse_args(argv)
    if args.command=='seeds':
        output=path(args.output)
        rows=extract(path(args.input_dir),output,output.with_name('seed_extraction_audit.csv'),path(args.supplement) if args.supplement else None)
        print(f'Wrote {len(rows)} seed rows to {output} and audit to {output.with_name("seed_extraction_audit.csv")}')
    elif args.command=='validate-seeds':
        rows=read_seeds(path(args.seeds));cfg=config_values(path(args.config),user_agent=args.user_agent)
        if args.limit is not None and args.limit<1:raise ValueError('--limit must be positive')
        for row in rows[:args.limit]:
            url=row['seed_url']
            # Revalidation must not leave a previous success usable after failure.
            row['canonical_url']=''
            if not url or row['validation_status']=='needs_resolution' or 'lga.sa.gov.au/sa-councils/councils-listing/' in url:
                row['validation_status']='needs_resolution';row['notes']=(row['notes']+'; ' if row['notes'] else '')+'Directory detail requires manual council-site resolution'
                continue
            fetch=None
            try:
                fetch=Fetcher(cfg,url,seed_validation=True)
                code,headers,body,final=fetch.follow(url)
                if code==200 and (cfg['allow_seed_redirects'] or urlsplit(final).netloc.lower()==urlsplit(url).netloc.lower()):
                    row['validation_status']='validated';row['canonical_url']=canonical(final)
                else:
                    row['validation_status']='failed';row['notes']=(row['notes']+'; ' if row['notes'] else '')+f'HTTP {code} or cross-origin redirect; manually review'
            except Exception as exc:
                row['validation_status']='failed';row['notes']=(row['notes']+'; ' if row['notes'] else '')+str(exc)
            finally:
                if fetch is not None and fetch.redirects:
                    audit='Seed redirects: '+'; '.join(f'{source} --{status}--> {destination}' for source,destination,status in fetch.redirects)
                    row['notes']=(row['notes']+'; ' if row['notes'] else '')+audit
                if fetch is not None:fetch.close()
        write_csv(path(args.output),SEED_COLUMNS,rows)
        print(f'Validated up to {args.limit or len(rows)} entries; wrote {path(args.output)}')
    elif args.command=='crawl':
        if args.limit is not None and args.limit<1 or args.max_pages is not None and args.max_pages<1:raise ValueError('Limits must be positive')
        crawl(path(args.seeds),path(args.config),path(args.output_dir),council=args.council,limit=args.limit,all_councils=args.all,max_pages=args.max_pages,start_year=args.start_year,end_year=args.end_year,retry_failed=args.retry_failed,refresh=args.refresh)
        print(f'Wrote crawl state and CSV outputs to {path(args.output_dir)}')
    else:
        rows=coverage(path(args.seeds),path(args.output_dir),args.start_year,args.end_year)
        print(f'Wrote {len(rows)} coverage cells to {path(args.output_dir)/"coverage.csv"}')
    return 0


if __name__=='__main__':
    try:sys.exit(main())
    except (ValueError, RuntimeError, FileNotFoundError) as exc:
        print(f'Error: {exc}',file=sys.stderr);sys.exit(2)

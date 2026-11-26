"""Cross-language classification regressions owned by the parent reviewer."""
import json
import subprocess
from pathlib import Path

import pytest
from src.python.crawler import classify

ROOT = Path(__file__).resolve().parents[2]
COUNCIL = 'Example Shire Council'
TABLES = '\nStatement of comprehensive income\nRevenue 1,000 900\nExpenses 800 700\nStatement of financial position\nAssets 2,000 1,800\nLiabilities 500 400\n'


def classify_in(language, tmp_path, title, text):
    if language == 'python':
        result = classify(COUNCIL, title, text)
        return result
    payload = tmp_path / 'classification.json'
    payload.write_text(json.dumps({'title': title, 'text': text, 'council': COUNCIL}))
    code = '''args <- commandArgs(trailingOnly=TRUE)
.libPaths(c(file.path(args[1], ".r-library"), .libPaths()))
source(file.path(args[1], "src/R/crawler.R"))
x <- jsonlite::fromJSON(args[2])
r <- classify_document(x$title, x$text, x$council)
cat(jsonlite::toJSON(r, auto_unbox=TRUE, na="null"))'''
    run = subprocess.run(['Rscript', '-e', code, str(ROOT), str(payload)], capture_output=True, text=True, timeout=30)
    assert run.returncode == 0, run.stdout + run.stderr
    result = json.loads(run.stdout)
    if isinstance(result['types'], str):
        result['types'] = [result['types']]
    return result


@pytest.mark.parametrize('language', ['python', 'r'])
def test_misleading_anchor_cannot_certify_annual_report(language, tmp_path):
    result = classify_in(language, tmp_path, 'Annual Report 2010-11',
                         COUNCIL + '\nFinancial Statements 2010-11\nFINAL\n' + TABLES)
    assert result['types'] == ['financial_report']
    assert result['verified']


@pytest.mark.parametrize('language', ['python', 'r'])
def test_calendar_title_precedes_comparative_year(language, tmp_path):
    result = classify_in(language, tmp_path, 'Annual Report 2011',
                         COUNCIL + '\nAnnual Report 2011\nFINAL\nCommunity outcomes.\nComparative figures for the year ended 30 June 2010.')
    assert result['year'] == 2011


@pytest.mark.parametrize('language', ['python', 'r'])
def test_nonannual_multiyear_period_requires_review(language, tmp_path):
    result = classify_in(language, tmp_path, 'Annual Report 2010-2025',
                         COUNCIL + '\nAnnual Report 2010-2025\nFINAL\nRetrospective publication.')
    assert not result['verified']


@pytest.mark.parametrize('language', ['python', 'r'])
def test_synonyms_of_one_statement_do_not_make_two_statements(language, tmp_path):
    result = classify_in(language, tmp_path, 'Financial Report 2010',
                         COUNCIL + '\nFinancial Report 2010\nFINAL\nCash flow statement\nReceipts 1,000 900\nPayments 800 700\nStatement of cash flows\nReceipts 1,000 900\nPayments 800 700\n')
    assert not result['verified']


@pytest.mark.parametrize('language', ['python', 'r'])
def test_unknown_publication_status_requires_review(language, tmp_path):
    result = classify_in(language, tmp_path, 'Annual Report 2010-11',
                         COUNCIL + '\nAnnual Report 2010-11\nCommunity outcomes.')
    assert result['status'] == 'unknown'
    assert not result['verified']


@pytest.mark.parametrize('language', ['python', 'r'])
def test_revised_final_publication_can_be_verified(language, tmp_path):
    result = classify_in(language, tmp_path, 'Revised Annual Report 2010-11',
                         COUNCIL + '\nAnnual Report 2010-11\nREVISED FINAL\nCommunity outcomes.')
    assert result['status'] == 'revised'
    assert result['verified']

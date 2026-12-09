"""Public seed validation fixtures; never send live council requests."""
import httpx
import pytest

import crawl_council_reports as cli
from src.python import crawler
from test_crawler import config, seed_file
from test_external_reports import external_server, settings


@pytest.fixture
def synthetic_network(monkeypatch):
    """Replace HTTP explicitly; keep URL/public checks and pinning setup real."""
    routes, calls, backends = {}, [], []
    original_init = crawler.Fetcher.__init__

    def handle(request):
        url = str(request.url.copy_with(fragment=None))
        calls.append(url)
        code, headers, body = routes.get(url, (404, {}, b''))
        return httpx.Response(code, headers=headers, content=body)

    def init(self, *args, **kwargs):
        original_init(self, *args, **kwargs)
        backends.append(self.client._transport._pool._network_backend)
        self.client.close()
        self.client = httpx.Client(transport=httpx.MockTransport(handle), follow_redirects=False)

    def addresses(host, port):
        if host in ('seed.example', 'final.example'):
            return ['8.8.8.8']
        raise ValueError('Non-public fixture destination: '+host)

    monkeypatch.setattr(crawler.Fetcher, '__init__', init)
    monkeypatch.setattr(crawler, 'public_addresses', addresses)
    return routes, calls, backends

def test_seed_redirect_setting_defaults_and_requires_boolean(tmp_path):
    path = tmp_path/'cfg.json'
    config(path)
    assert crawler.config_values(path)['allow_seed_redirects'] is False
    for invalid in (1, 'true', None):
        settings(path, allow_seed_redirects=invalid)
        with pytest.raises(ValueError, match='allow_seed_redirects'):
            crawler.config_values(path)


def test_seed_redirect_validation_uses_pinned_transport_without_document_mode(tmp_path, external_server):
    base, calls, _ = external_server
    seeds, cfg, output = tmp_path/'seeds.csv', tmp_path/'cfg.json', tmp_path/'validated.csv'
    seed_file(seeds, base+'public-redirect', 'unvalidated')
    settings(cfg, allow_seed_redirects=True, allow_external_report_downloads=False)
    assert cli.main(['validate-seeds', '--seeds', str(seeds), '--output', str(output), '--config', str(cfg)]) == 0
    row = crawler.read_seeds(output)[0]
    assert row['validation_status'] == 'validated'
    assert row['seed_url'] == base+'public-redirect'
    assert row['canonical_url'] == base.replace('council.example', 'documents.example')+'document.pdf'
    assert 'seed redirect' in row['notes'].lower()
    assert row['seed_url'] in row['notes'] and row['canonical_url'] in row['notes']
    assert ('documents.example', '/robots.txt') in calls
    assert ('documents.example', '/document.pdf') in calls


def test_failed_revalidation_clears_stale_canonical(tmp_path, external_server):
    base, calls, _ = external_server
    seeds, cfg, output = tmp_path/'seeds.csv', tmp_path/'cfg.json', tmp_path/'validated.csv'
    seed_file(seeds, base+'private-redirect')
    rows = crawler.read_seeds(seeds)
    rows[0]['canonical_url'] = 'https://stale.example/'
    crawler.write_csv(seeds, cli.SEED_COLUMNS, rows)
    settings(cfg, allow_seed_redirects=True, allow_external_report_downloads=False)
    cli.main(['validate-seeds', '--seeds', str(seeds), '--output', str(output), '--config', str(cfg)])
    row = crawler.read_seeds(output)[0]
    assert row['validation_status'] == 'failed'
    assert row['canonical_url'] == ''
    assert row['seed_url'] == base+'private-redirect'
    assert '127.0.0.1/private.pdf' in row['notes']
    assert not any(path == '/private.pdf' for _, path in calls)


def test_malformed_seed_fails_without_leaving_stale_validation(tmp_path):
    seeds, cfg, output = tmp_path/'seeds.csv', tmp_path/'cfg.json', tmp_path/'validated.csv'
    seed_file(seeds, 'http://[broken')
    settings(cfg, allow_seed_redirects=True, allow_external_report_downloads=False)
    cli.main(['validate-seeds', '--seeds', str(seeds), '--output', str(output), '--config', str(cfg)])
    row = crawler.read_seeds(output)[0]
    assert row['validation_status'] == 'failed'
    assert row['canonical_url'] == ''
    assert row['seed_url'] == 'http://[broken'


@pytest.mark.parametrize('target', ['https://seed.example/landing', 'https://final.example/landing'])
def test_public_https_seed_upgrade_is_canonical_and_audited(tmp_path, synthetic_network, target):
    routes, calls, backends = synthetic_network
    source = 'http://seed.example/'
    routes[source] = (301, {'location': target+'#section'}, b'')
    routes[target] = (200, {}, b'ok')
    seeds, cfg, output = tmp_path/'seeds.csv', tmp_path/'cfg.json', tmp_path/'validated.csv'
    seed_file(seeds, source, 'unvalidated')
    settings(cfg, allow_seed_redirects=True, allow_external_report_downloads=False, respect_robots=False)
    cli.main(['validate-seeds', '--seeds', str(seeds), '--output', str(output), '--config', str(cfg)])
    row = crawler.read_seeds(output)[0]
    assert row['validation_status'] == 'validated'
    assert row['seed_url'] == source
    assert row['canonical_url'] == target
    assert source in row['notes'] and target in row['notes'] and '301' in row['notes']
    assert all(isinstance(backend, crawler.PublicNetworkBackend) for backend in backends)
    assert calls == [source, target]


@pytest.mark.parametrize('respect_robots', [False, True])
@pytest.mark.parametrize('target', ['http://127.0.0.1/private', 'http://169.254.169.254/private',
    'http://localhost/private', 'http://[::1]/private', 'file:///private',
    'https://user:password@final.example/private'])
def test_seed_redirect_guard_applies_without_external_download_mode(tmp_path, synthetic_network, respect_robots, target):
    routes, calls, _ = synthetic_network
    source = 'http://seed.example/'
    routes[source] = (302, {'location': target}, b'')
    cfg = tmp_path/'cfg.json'
    settings(cfg, allow_seed_redirects=True, allow_external_report_downloads=False, respect_robots=respect_robots)
    fetch = crawler.Fetcher(crawler.config_values(cfg), source, seed_validation=True)
    try:
        assert fetch.document_mode is False
        with pytest.raises(ValueError):
            fetch.follow(source)
        assert fetch.redirects[-1] == (source, target, 302)
        assert not any('/private' in url for url in calls)
    finally:
        fetch.close()


def test_seed_initial_and_robots_destinations_are_guarded(tmp_path, synthetic_network):
    routes, calls, _ = synthetic_network
    source = 'http://seed.example/'
    routes[source+'robots.txt'] = (302, {'location': 'http://127.0.0.1/private'}, b'')
    cfg = tmp_path/'cfg.json'
    settings(cfg, allow_seed_redirects=True, allow_external_report_downloads=False)
    fetch = crawler.Fetcher(crawler.config_values(cfg), source, seed_validation=True)
    try:
        with pytest.raises(PermissionError, match='Robots'):
            fetch.follow(source)
        assert calls == [source+'robots.txt']
        with pytest.raises(ValueError, match='Non-public'):
            fetch.follow('http://127.0.0.1/private')
        assert calls == [source+'robots.txt']
    finally:
        fetch.close()


@pytest.mark.parametrize('respect_robots', [True, False])
def test_seed_redirect_target_obeys_robots_setting(tmp_path, synthetic_network, respect_robots):
    routes, calls, _ = synthetic_network
    source, target = 'http://seed.example/', 'https://final.example/blocked'
    routes[source] = (302, {'location': target}, b'')
    routes[target] = (200, {}, b'ok')
    routes['https://final.example/robots.txt'] = (200, {}, b'User-agent: *\nDisallow: /blocked\n')
    cfg = tmp_path/'cfg.json'
    settings(cfg, allow_seed_redirects=True, allow_external_report_downloads=False, respect_robots=respect_robots)
    fetch = crawler.Fetcher(crawler.config_values(cfg), source, seed_validation=True)
    try:
        if respect_robots:
            with pytest.raises(PermissionError, match='robots'):
                fetch.follow(source)
            assert target not in calls
        else:
            assert fetch.follow(source)[0] == 200
            assert calls == [source, target]
    finally:
        fetch.close()


@pytest.mark.parametrize('redirect_count,success', [(5, True), (6, False)])
def test_seed_redirect_existing_six_request_limit(tmp_path, synthetic_network, redirect_count, success):
    routes, calls, _ = synthetic_network
    source = 'http://seed.example/'
    for hop in range(redirect_count):
        current = source if hop == 0 else source+str(hop)
        routes[current] = (302, {'location': source+str(hop+1)}, b'')
    routes[source+str(redirect_count)] = (200, {}, b'ok')
    cfg = tmp_path/'cfg.json'
    settings(cfg, allow_seed_redirects=True, allow_external_report_downloads=False, respect_robots=False)
    fetch = crawler.Fetcher(crawler.config_values(cfg), source, seed_validation=True)
    try:
        if success:
            assert fetch.follow(source)[3] == source+str(redirect_count)
        else:
            with pytest.raises(ValueError, match='Redirect limit'):
                fetch.follow(source)
        assert len(calls) == 6
        assert len(fetch.redirects) == redirect_count
    finally:
        fetch.close()


@pytest.mark.parametrize('status', [204, 403, 404, 500])
def test_seed_non200_final_cannot_preserve_validated_state(tmp_path, synthetic_network, status):
    routes, calls, _ = synthetic_network
    source, target = 'http://seed.example/', 'https://final.example/'
    routes[source] = (302, {'location': target}, b'')
    routes[target] = (status, {}, b'not ok')
    seeds, cfg, output = tmp_path/'seeds.csv', tmp_path/'cfg.json', tmp_path/'validated.csv'
    seed_file(seeds, source)
    settings(cfg, allow_seed_redirects=True, allow_external_report_downloads=False, respect_robots=False, max_retries=0)
    cli.main(['validate-seeds', '--seeds', str(seeds), '--output', str(output), '--config', str(cfg)])
    row = crawler.read_seeds(output)[0]
    assert row['validation_status'] == 'failed'
    assert row['canonical_url'] == ''
    assert str(status) in row['notes'] and target in row['notes']


@pytest.mark.parametrize('document_mode', [True, False])
def test_seed_permission_does_not_expand_ordinary_crawl_scope(tmp_path, synthetic_network, document_mode):
    routes, calls, _ = synthetic_network
    source = 'http://seed.example/'
    cfg = tmp_path/'cfg.json'
    settings(cfg, allow_seed_redirects=True, allow_external_report_downloads=False, respect_robots=False)
    fetch = crawler.Fetcher(crawler.config_values(cfg), source)
    fetch.document_mode = document_mode
    try:
        for target in ('https://final.example/news', 'https://final.example/report.pdf'):
            assert not fetch.permitted(target)
            with pytest.raises(ValueError, match='Out-of-scope'):
                fetch.follow(target)
        assert calls == []
    finally:
        fetch.close()

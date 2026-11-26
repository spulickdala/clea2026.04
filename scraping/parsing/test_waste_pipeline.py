import csv
import hashlib
import json
from pathlib import Path
from tempfile import TemporaryDirectory
import unittest
from unittest.mock import patch

import waste_convert
import waste_pipeline as pipeline


class PipelineTest(unittest.TestCase):
    def test_mines_manifest_linked_report_with_physical_page_evidence(self):
        with TemporaryDirectory() as directory:
            root = Path(directory)
            reports = root / 'reports'
            reports.mkdir()
            pdf = reports / 'example.pdf'
            pdf.write_bytes(b'%PDF-test fixture; conversion tested separately')
            digest = hashlib.sha256(pdf.read_bytes()).hexdigest()
            parsed = root / 'parsed'
            markdown = parsed / 'markdown'
            markdown.mkdir(parents=True)
            quote = 'The council-wide FOGO collection commenced in October 2022.'
            (markdown / 'example.pdf.md').write_text(quote, encoding='utf-8')
            (markdown / 'example.pdf.pages.json').write_text(json.dumps({
                'sha256': digest, 'pages': [{'page': 1, 'text': 'Example Council Annual Report 2022–23'},
                                            {'page': 2, 'text': quote}],
            }), encoding='utf-8')
            manifest = root / 'report_manifest.csv'
            rows = [
                dict(document_id='doc-1', council_id='example', council_name='Example Council',
                     local_path='reports/example.pdf', sha256=digest, period_label='2022-23',
                     period_end_year='2023', verification_status='needs_review',
                     document_status='final', report_type='annual_report'),
                dict(document_id='doc-2', council_id='empty', council_name='Empty Council',
                     local_path='', sha256='', period_label='', period_end_year='',
                     verification_status='download_failed', document_status='unknown', report_type='unknown'),
            ]
            with manifest.open('w', newline='', encoding='utf-8') as stream:
                writer = csv.DictWriter(stream, fieldnames=list(rows[0]))
                writer.writeheader()
                writer.writerows(rows)
            calls = []

            def backend(prompt):
                calls.append(prompt)
                return json.dumps({'observations': [dict(
                    kind='organics', page=2, quote=quote, description=quote,
                    event_type='fogo_full_rollout', date='2022-10', date_precision='month',
                    service_scope='council-wide',
                )]})

            kwargs = dict(reports=reports, manifest=manifest, parsed=parsed,
                          profiles=parsed / 'profiles', backend=backend, model_key='fixture')
            self.assertEqual(pipeline.mine(**kwargs)['profiles'], 2)
            with patch.object(pipeline, 'load_pages', side_effect=AssertionError('finished document reopened')):
                second = pipeline.mine(**kwargs)
            self.assertEqual(second['profiles'], 2)
            self.assertEqual(second['profiles_cached'], 2)
            result = json.loads((parsed / 'profiles/example.json').read_text())
            self.assertEqual(result['fogo_profile']['fogo_implementation_date'], '2022-10')
            evidence = result['fogo_profile']['supporting_evidence'][0]['evidence']
            self.assertEqual(evidence['page'], 2)
            self.assertEqual(evidence['file'], 'reports/example.pdf')
            self.assertEqual(evidence['quote_check'], 'exact')
            self.assertEqual(len(calls), 1)
            empty = json.loads((parsed / 'profiles/empty.json').read_text())
            self.assertEqual(empty['fogo_profile']['fogo_status'], 'no_evidence')
            self.assertEqual(empty['documents'][0]['processing_status'], 'download_failed')

    def test_manifest_paths_cannot_leave_reports(self):
        with TemporaryDirectory() as directory:
            reports = Path(directory) / 'reports'
            reports.mkdir()
            (reports.parent / 'outside.pdf').touch()
            self.assertIsNone(pipeline.report_path('reports/../outside.pdf', reports))
            self.assertIsNone(pipeline.report_path('/tmp/outside.pdf', reports))

    def test_pilot_requires_isolated_profile_output(self):
        args = pipeline.parser().parse_args(['mine', '--council', 'example'])
        with self.assertRaises(SystemExit):
            pipeline.run(args)

    def test_docs_do_not_establish_period_with_comparative_body_text(self):
        pages = [{'page': 1, 'text': 'Example Council Annual Report 2023–24'},
                 {'page': 8, 'text': '2022–23 comparisons'}]
        self.assertTrue(pipeline.period_supported('2023-24', pages))
        self.assertFalse(pipeline.period_supported('2022-23', pages))
        self.assertFalse(pipeline.period_supported(None, pages))

    def test_hermes_adapter_reads_final_result_and_uses_no_tools(self):
        from waste_hermes import hermes_backend
        from subprocess import CompletedProcess

        stdout = '\n'.join(json.dumps(event) for event in (
            {'type': 'system', 'subtype': 'init'}, {'type': 'text', 'text': 'partial'},
            {'type': 'result', 'exit_code': 0, 'text': '{"observations":[]}'},
        ))
        with patch('waste_hermes.subprocess.run', return_value=CompletedProcess([], 0, stdout, '')) as runner:
            backend = hermes_backend('hermes', 'openai-codex', 'test-model', 'medium', 90)
            self.assertEqual(backend('synthetic excerpt'), '{"observations":[]}')
        args = runner.call_args.args[0]
        self.assertEqual(args[args.index('--toolsets') + 1], '')
        self.assertEqual(args[args.index('--query-file') + 1], '-')
        self.assertIn('synthetic excerpt', runner.call_args.kwargs['input'])
        self.assertNotIn('synthetic excerpt', args)
        self.assertNotIn('--api-key', args)

    def test_hermes_rejects_tool_events_and_failed_turns(self):
        from waste_hermes import hermes_backend
        from subprocess import CompletedProcess

        backend = hermes_backend('hermes', 'openai-codex', 'test-model', 'medium', 90)
        for events in ([{'type': 'tool_use'}, {'type': 'result', 'exit_code': 0, 'text': '{}'}],
                       [{'type': 'result', 'exit_code': 2, 'text': '{}'}]):
            with self.subTest(events=events), patch('waste_hermes.subprocess.run', return_value=CompletedProcess(
                [], 0, '\n'.join(map(json.dumps, events)), '',
            )), self.assertRaises(RuntimeError):
                backend('example')

    def test_new_pdf_waits_for_manifest_and_only_affected_profile_changes(self):
        with TemporaryDirectory() as temporary:
            root = Path(temporary)
            reports, parsed = root / 'reports', root / 'parsed'
            reports.mkdir()
            profiles, output = parsed / 'profiles', parsed / 'lga_status.csv'
            manifest, roster = root / 'report_manifest.csv', root / 'roster.csv'
            roster.write_text('Notes\nLGA code (2025),LGA name (2025),State\n'
                              '10001,Example,New South Wales\n10002,Another,New South Wales\n'
                              '10003,Uncovered,New South Wales\n', encoding='utf-8')

            def add_pdf(label, number, text):
                path = reports / f'{label}-{number}.pdf'
                path.write_text(text, encoding='utf-8')
                return dict(document_id=f'{label}-{number}', council_id=label,
                            council_name=f'{label.title()} Council', state_territory='NSW',
                            local_path=f'reports/{path.name}', sha256=hashlib.sha256(text.encode()).hexdigest(),
                            period_label='2022-23', period_end_year='2023', verification_status='verified',
                            document_status='final', report_type='annual_report')

            quote = 'FOGO launched in October 2022 as the standard household service.'
            rows = [add_pdf('example', 1, quote), add_pdf('another', 1, 'Community Library Report.')]

            def save_manifest():
                with manifest.open('w', newline='', encoding='utf-8') as stream:
                    writer = csv.DictWriter(stream, fieldnames=list(rows[0]))
                    writer.writeheader()
                    writer.writerows(rows)

            def render(_converter, path, digest):
                text = path.read_text(encoding='utf-8')
                return text.encode(), json.dumps({'sha256': digest,
                    'pages': [{'page': 1, 'text': text}]}).encode()

            calls = []

            def backend(prompt):
                calls.append(prompt)
                if quote in prompt:
                    item = dict(kind='organics', page=1, quote=quote, description=quote,
                                event_type='fogo_full_rollout', date='2022-10', date_precision='month')
                else:
                    text = 'Landfill waste collected: 25 tonnes.'
                    self.assertIn(text, prompt)
                    item = dict(kind='waste', page=1, quote=text, description=text, value='25', unit='tonnes')
                return json.dumps({'observations': [item]})

            def status():
                return pipeline.refresh_status(reports=reports, manifest=manifest, parsed=parsed, profiles=profiles,
                                               roster=roster, output=output)

            kwargs = dict(reports=reports, manifest=manifest, parsed=parsed, profiles=profiles,
                          backend=backend, model_key='test-model')
            save_manifest()
            with patch.object(waste_convert, '_make_converter'), patch.object(waste_convert, '_render', side_effect=render):
                self.assertEqual(waste_convert.convert_all(reports, parsed)['converted'], 2)
                self.assertEqual(pipeline.mine(**kwargs)['profiles'], 2)
                self.assertEqual(len(calls), 1)
                with patch.object(waste_convert, '_sha256_file', side_effect=AssertionError('PDF reopened')), \
                        patch.object(waste_convert, '_read_cached', side_effect=AssertionError('Markdown reopened')), \
                        patch.object(pipeline, 'load_pages', side_effect=AssertionError('page sidecar reopened')):
                    self.assertEqual(waste_convert.convert_all(reports, parsed)['cached'], 2)
                    self.assertEqual(pipeline.mine(**kwargs)['profiles_cached'], 2)
                    self.assertEqual(status()['awaiting_manifest'], 0)
                self.assertEqual(len(calls), 1)
                unaffected = profiles / 'another.json'
                before = unaffected.stat().st_mtime_ns
                late = add_pdf('example', 2, 'Landfill waste collected: 25 tonnes.')
                self.assertEqual(waste_convert.convert_all(reports, parsed)['converted'], 1)
                self.assertEqual(status()['awaiting_manifest'], 1)
                self.assertEqual(pipeline.mine(**kwargs)['profiles_cached'], 2)
                self.assertEqual(len(calls), 1)
                rows.append(late)
                save_manifest()
                self.assertEqual(status()['awaiting_manifest'], 0)
                with output.open(newline='', encoding='utf-8') as stream:
                    progress = {row['lga_code']: row for row in csv.DictReader(stream)}
                self.assertEqual(progress['10001']['pending_pdfs'], '1')
                self.assertEqual(pipeline.mine(**kwargs)['profiles_cached'], 1)
                self.assertEqual(len(calls), 2)
                self.assertEqual(unaffected.stat().st_mtime_ns, before)
                self.assertEqual(status()['rows'], 3)
                with output.open(newline='', encoding='utf-8') as stream:
                    progress = {row['lga_code']: row for row in csv.DictReader(stream)}
                self.assertEqual(progress['10001']['mined_pdfs'], '2')
                self.assertEqual(progress['10003']['match_status'], 'unmatched')
                result = json.loads((profiles / 'example.json').read_text(encoding='utf-8'))
                self.assertEqual(result['waste_data'][0]['evidence']['file'], 'reports/example-2.pdf')


if __name__ == '__main__':
    unittest.main()

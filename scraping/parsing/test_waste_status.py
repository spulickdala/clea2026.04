import csv
from pathlib import Path
from tempfile import TemporaryDirectory
import unittest
from unittest.mock import patch


class WasteStatusTest(unittest.TestCase):
    def setUp(self):
        directory = TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        root = Path(directory.name)
        self.roster = root / 'roster.csv'
        self.manifest = root / 'manifest.csv'
        self.aliases = root / 'aliases.csv'
        self.output = root / 'status' / 'national.csv'
        self.write_manifest([])

    def write_roster(self, rows):
        self.write_csv(self.roster, [
            ('Synthetic 2025 roster',), ('Notes, not a header',), (),
            ('State', 'LGA code (2025)', 'LGA name (2025)', 'Extra'),
            *((state, code, name, '') for code, name, state in rows),
        ])

    def write_manifest(self, rows, *, paths=True):
        fields = ('council_id', 'council_name', 'state_territory')
        self.write_csv(self.manifest, [fields + (('local_path',) if paths else ()), *rows])

    @staticmethod
    def write_csv(path, rows):
        with path.open('w', encoding='utf-8-sig', newline='') as stream:
            csv.writer(stream).writerows(rows)

    def run_status(self, snapshots=None, *, aliases=None):
        import waste_status

        result = waste_status.write_status(
            self.roster, self.manifest, {} if snapshots is None else snapshots,
            self.output, aliases=aliases,
        )
        with self.output.open(encoding='utf-8', newline='') as stream:
            return result, list(csv.DictReader(stream))

    def test_roster_preserves_codes_labels_order_and_unincorporated_rows(self):
        self.write_roster([
            ('90001', 'Unincorporated ACT', 'Australian Capital Territory'),
            ('01002', ' Example, City (C) ', 'New South Wales'),
            ('99399', 'Unincorp. Other Territories', 'Other Territories'),
            ('', 'Australia', ''),
        ])
        result, rows = self.run_status()
        self.assertEqual(result, {'rows': 3, 'match': {'unmatched': 3},
                                  'progress': {'not_matched': 3}, 'unassigned_manifest_councils': []})
        self.assertEqual([row['lga_code'] for row in rows], ['90001', '01002', '99399'])
        self.assertEqual(rows[0]['state'], 'Australian Capital Territory')
        self.assertEqual(rows[0]['is_unincorporated'], 'true')
        self.assertEqual(rows[1]['is_unincorporated'], 'false')
        self.assertEqual(rows[2]['is_unincorporated'], 'true')
        self.assertEqual(rows[1]['lga_name'], ' Example, City (C) ')
        self.assertEqual(rows[0]['fogo_status'], '')

    def test_roster_total_can_be_in_state_column_without_discarding_valid_codes(self):
        self.write_roster([('10001', 'One', ''), ('', 'Total', 'Australia')])
        result, rows = self.run_status()
        self.assertEqual(result['rows'], 1)
        self.assertEqual(rows[0]['state'], '')
        self.assertEqual(rows[0]['match_status'], 'unmatched')

    def test_invalid_or_duplicate_roster_codes_leave_output_untouched(self):
        self.output.parent.mkdir()
        for code in ['1001', '01002.0', '０１００２', ' 01003', '01002', '']:
            with self.subTest(code=code):
                self.output.write_text('previous\n', encoding='utf-8')
                self.write_roster([('01002', 'Example', 'NSW'), (code, 'Other', 'NSW')])
                with self.assertRaisesRegex(ValueError, 'LGA code'):
                    self.run_status()
                self.assertEqual(self.output.read_text(encoding='utf-8'), 'previous\n')

    def test_automatic_matches_require_equal_state_and_conservative_name_variants(self):
        self.write_roster([
            ('10001', "Break O’Day (M)", 'Tasmania'),
            ('10002', 'Blue Hills (C)', 'Victoria'),
            ('10003', 'Green Valley (S)', 'VIC'),
            ('10004', 'Oak Creek', 'WA'),
            ('10005', 'River & Bay (DC)', 'South Australia'),
            ('10006', 'Meadow (S)', 'Victoria'),
        ])
        self.write_manifest([
            ('tas-day', 'Break ODay Council', 'TAS', ''),
            ('vic-hills', 'City of Blue Hills', 'VIC', ''),
            ('nsw-hills', 'City of Blue Hills', 'NSW', ''),
            ('vic-valley', 'Green Valley City Council', 'VIC', ''),
            ('wa-creek', 'Oak Creeks Council', 'WA', ''),
            ('sa-river', 'District Council of River and Bay', 'SA', ''),
            ('vic-meadow', 'Shire of The Meadow', 'VIC', ''),
        ])
        result, rows = self.run_status()
        self.assertEqual([row['council_id'] for row in rows],
                         ['tas-day', 'vic-hills', '', '', 'sa-river', ''])
        self.assertEqual(rows[0]['council_name'], 'Break ODay Council')
        self.assertEqual(result['match'], {'matched': 3, 'unmatched': 3})

    def test_forward_and_reverse_collisions_are_not_assigned(self):
        self.write_roster([
            ('10001', 'Twin (A)', 'NSW'), ('10002', 'Twin (C)', 'NSW'),
            ('10003', 'Fork (C)', 'NSW'), ('10004', 'North', 'NSW'),
        ])
        self.write_manifest([
            ('twin', 'Twin City Council', 'NSW', ''),
            ('fork-a', 'City of Fork', 'NSW', ''),
            ('fork-b', 'Fork Council', 'NSW', ''),
            ('north', 'North Council', 'NSW', ''),
            ('north', 'North Council', 'QLD', ''),
        ])
        result, rows = self.run_status({'twin': {'fogo_status': 'operational'}})
        self.assertEqual(result['match'], {'ambiguous': 4})
        self.assertEqual([row['match_candidates'] for row in rows],
                         ['twin', 'twin', 'fork-a;fork-b', 'north'])
        self.assertTrue(all(not row['council_id'] and not row['fogo_status'] for row in rows))

    def test_aliases_override_name_matching_and_can_link_unincorporated_act(self):
        self.write_roster([
            ('90001', 'Unincorporated ACT', 'ACT'),
            ('90002', 'Other (A)', 'ACT'),
            ('90003', 'Other (C)', 'ACT'),
            ('90004', 'Other (T)', 'ACT'),
        ])
        self.write_manifest([
            ('act-service', 'Territory Service Directorate', 'ACT', ''),
            ('act-other', 'Other City Council', 'ACT', ''),
            ('act-town', 'Town of Other', 'ACT', ''),
        ])
        self.write_csv(self.aliases, [('lga_code', 'council_id'), ('90001', 'act-service'),
                                      ('90002', 'act-other')])
        result, rows = self.run_status({'act-service': {'fogo_status': 'operational'}},
                                       aliases=self.aliases)
        self.assertEqual([row['match_status'] for row in rows],
                         ['alias', 'alias', 'ambiguous', 'matched'])
        self.assertEqual([row['council_id'] for row in rows],
                         ['act-service', 'act-other', '', 'act-town'])
        self.assertEqual(rows[0]['is_unincorporated'], 'true')
        self.assertEqual(rows[0]['fogo_status'], 'operational')
        self.assertEqual(rows[2]['match_candidates'], 'act-other')
        self.assertEqual(result['match'], {'alias': 2, 'ambiguous': 1, 'matched': 1})

    def test_aliases_must_be_valid_unique_and_reference_known_keys(self):
        self.write_roster([('10001', 'One', 'NSW'), ('10002', 'Two', 'NSW')])
        self.write_manifest([('one', 'One', 'NSW', ''), ('two', 'Two', 'NSW', '')])
        examples = [
            ([('10001', 'one'), ('10001', 'one')], 'duplicate alias LGA code'),
            ([('10001', 'one'), ('10001', 'two')], 'duplicate alias LGA code'),
            ([('10001', 'one'), ('10002', 'one')], 'duplicate alias council_id'),
            ([('99999', 'one')], 'unknown alias LGA code'),
            ([('10001', 'unknown')], 'unknown alias council_id'),
            ([('1234', 'one')], 'invalid alias LGA code'),
            ([('10001 ', 'one')], 'invalid alias LGA code'),
        ]
        for rows, message in examples:
            with self.subTest(rows=rows):
                self.write_csv(self.aliases, [('lga_code', 'council_id'), *rows])
                with self.assertRaisesRegex(ValueError, message):
                    self.run_status(aliases=self.aliases)
                self.assertFalse(self.output.exists())

    def test_manifest_only_counts_registered_paths_without_reading_pdfs(self):
        self.write_roster([('10001', 'One', 'NSW'), ('10002', 'Two', 'NSW')])
        self.write_manifest([
            ('one', 'One Council', 'NSW', 'reports/missing/a.PDF'),
            ('one', 'One Council', 'NSW', 'missing/a.PDF'),
            ('one', 'One Council', 'NSW', 'reports/missing/b.pdf'),
            ('one', 'One Council', 'NSW', 'reports/../outside.pdf'),
            ('one', 'One Council', 'NSW', '/outside.pdf'),
            ('one', 'One Council', 'NSW', 'notes.txt'),
            ('two', 'Two Council', 'NSW', ''),
        ])
        result, rows = self.run_status()
        self.assertEqual(result['progress'], {'linked': 1, 'no_links': 1})
        self.assertEqual([row['linked_pdfs'] for row in rows], ['2', '0'])
        for row in rows:
            for key in ('converted_pdfs', 'mined_pdfs', 'pending_pdfs', 'failed_pdfs',
                        'review_pdfs', 'latest_report_period', 'fogo_status',
                        'fogo_implementation_date', 'profile_path'):
                self.assertEqual(row[key], '')

        self.write_manifest([('one', 'One Council', 'NSW')], paths=False)
        result, rows = self.run_status()
        self.assertEqual(result['progress'], {'unknown': 1, 'not_matched': 1})
        self.assertEqual(rows[0]['linked_pdfs'], '')

    def test_snapshots_supply_progress_and_policy_without_inventing_values(self):
        ids = ['mined', 'converted', 'partial', 'pending', 'failed', 'review', 'empty']
        self.write_roster([(f'1000{i}', ident.title(), 'NSW') for i, ident in enumerate(ids)])
        self.write_manifest([(ident, ident.title(), 'NSW', '') for ident in ids])
        result, rows = self.run_status({
            'mined': dict(linked_pdfs=2, converted_pdfs=2, mined_pdfs=2, pending_pdfs=0,
                          failed_pdfs=0, review_pdfs=0, latest_report_period='2024–25',
                          fogo_status='operational', fogo_implementation_date='2025-02',
                          profile_path='profiles/mined.json'),
            'converted': {'linked_pdfs': 2, 'converted_pdfs': 2},
            'partial': {'linked_pdfs': 2, 'converted_pdfs': 2, 'mined_pdfs': 1},
            'pending': {'linked_pdfs': 2, 'pending_pdfs': 1},
            'failed': {'linked_pdfs': 2, 'pending_pdfs': 1, 'failed_pdfs': 1},
            'review': {'linked_pdfs': 2, 'review_pdfs': 1, 'failed_pdfs': 1},
            'empty': {'linked_pdfs': 0, 'converted_pdfs': 0, 'fogo_status': None},
            'not-in-roster': {'fogo_status': 'never shown'},
        })
        expected = [*ids[:-1], 'no_links']
        self.assertEqual([row['progress_status'] for row in rows], expected)
        self.assertEqual(result['progress'], dict.fromkeys(expected, 1))
        self.assertEqual(rows[0]['linked_pdfs'], '2')
        self.assertEqual(rows[0]['failed_pdfs'], '0')
        self.assertEqual(rows[0]['latest_report_period'], '2024–25')
        self.assertEqual(rows[0]['fogo_status'], 'operational')
        self.assertEqual(rows[0]['fogo_implementation_date'], '2025-02')
        self.assertEqual(rows[0]['profile_path'], 'profiles/mined.json')
        self.assertEqual(rows[1]['mined_pdfs'], '')
        self.assertEqual(rows[1]['fogo_status'], '')
        self.assertEqual(rows[-1]['fogo_status'], '')

    def test_invalid_snapshot_count_cannot_replace_published_csv(self):
        self.write_roster([('10001', 'One', 'NSW')])
        self.write_manifest([('one', 'One Council', 'NSW', '')])
        self.output.parent.mkdir()
        self.output.write_text('previous\n', encoding='utf-8')
        for invalid in (-1, True, 1.5, '1'):
            with self.subTest(invalid=invalid):
                with self.assertRaisesRegex(ValueError, 'one.*mined_pdfs'):
                    self.run_status({'one': {'mined_pdfs': invalid}})
                self.assertEqual(self.output.read_text(encoding='utf-8'), 'previous\n')

    def test_failed_atomic_replace_preserves_existing_csv_and_removes_temp_file(self):
        self.write_roster([('10001', 'One', 'NSW')])
        self.output.parent.mkdir()
        self.output.write_text('previous\n', encoding='utf-8')

        def refuse_replace(temp, destination):
            self.assertEqual(temp.parent, destination.parent)
            with temp.open(encoding='utf-8', newline='') as stream:
                self.assertEqual([row['lga_code'] for row in csv.DictReader(stream)], ['10001'])
            self.assertEqual(destination.read_text(encoding='utf-8'), 'previous\n')
            raise OSError('synthetic replacement failure')

        with patch.object(Path, 'replace', autospec=True, side_effect=refuse_replace):
            with self.assertRaisesRegex(OSError, 'synthetic replacement failure'):
                self.run_status()
        self.assertEqual(list(self.output.parent.iterdir()), [self.output])
        self.assertEqual(self.output.read_text(encoding='utf-8'), 'previous\n')

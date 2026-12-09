import os
import tempfile
import unittest
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
from threading import Barrier
from unittest.mock import patch


class MineStateTests(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name)
        self.parsed = self.root / "parsed"

    def test_completed_reports_survive_reopening(self):
        from waste_mine_state import MineState

        payload = {
            "document": {"doc_id": "synthetic", "report_period": None},
            "observations": [{"page": 4, "quote": "Organics trial"}],
            "pages": [{"page": 4, "text": "Organics trial began."}],
            "processing_status": "mined",
        }
        with MineState(self.parsed) as state:
            self.assertIsNone(state.get("report-v1"))
            self.assertIsNone(state.put("report-v1", payload))
        self.assertTrue((self.parsed / "mining.sqlite3").is_file())
        with MineState(self.parsed) as state:
            self.assertEqual(state.get("report-v1"), payload)
            self.assertIsNone(state.get("report-v2"))

    def test_failed_payload_serialization_preserves_previous_state(self):
        from waste_mine_state import MineState

        with MineState(self.parsed) as state:
            state.put("complete", {"observations": []})
            with self.assertRaises(TypeError):
                state.put("complete", {"observations": object()})
            with self.assertRaises(ValueError):
                state.put("failed", {"value": float("nan")})
            self.assertEqual(state.get("complete"), {"observations": []})
            self.assertIsNone(state.get("failed"))

    def test_put_rejects_non_dict_payloads(self):
        from waste_mine_state import MineState

        with MineState(self.parsed) as state:
            with self.assertRaises(TypeError):
                state.put("not-a-report", [])
            self.assertIsNone(state.get("not-a-report"))

    def test_independent_writers_commit_before_leaving_context(self):
        from waste_mine_state import MineState

        barrier = Barrier(2, timeout=10)

        def write_and_read(other, own):
            with MineState(self.parsed) as state:
                barrier.wait()
                state.put(own, {"writer": own})
                barrier.wait()
                return state.get(other)

        with ThreadPoolExecutor(max_workers=2) as pool:
            first = pool.submit(write_and_read, "second", "first")
            second = pool.submit(write_and_read, "first", "second")
            self.assertEqual(first.result(), {"writer": "second"})
            self.assertEqual(second.result(), {"writer": "first"})

    def test_profiles_persist_by_path_and_key_without_opening_json(self):
        from waste_mine_state import MineState

        profile = self.root / "council.json"
        profile.write_text('{"lga":"Synthetic"}', encoding="utf-8")
        with MineState(self.parsed) as state:
            self.assertFalse(state.profile_current(profile, "profile-v1"))
            with patch.object(Path, "open", side_effect=AssertionError("profile opened")):
                self.assertIsNone(state.record_profile(profile, "profile-v1"))
        with MineState(self.parsed) as state:
            with patch.object(Path, "open", side_effect=AssertionError("profile opened")):
                self.assertTrue(state.profile_current(profile, "profile-v1"))
            self.assertFalse(state.profile_current(profile, "profile-v2"))
            self.assertFalse(state.profile_current(self.root / "other.json", "profile-v1"))
            state.record_profile(profile, "profile-v2")
            self.assertTrue(state.profile_current(profile, "profile-v2"))
            self.assertFalse(state.profile_current(profile, "profile-v1"))

    def test_missing_and_atomic_replacements_invalidate_profiles(self):
        from waste_mine_state import MineState

        profile = self.root / "council.json"
        profile.write_text('{"ok":1}', encoding="utf-8")
        with MineState(self.parsed) as state:
            state.record_profile(profile, "profile-v1")
            original = profile.stat()
            replacement = self.root / "replacement.json"
            replacement.write_text("broken!!", encoding="utf-8")
            os.utime(replacement, ns=(original.st_atime_ns, original.st_mtime_ns))
            replacement.replace(profile)
            self.assertEqual(profile.stat().st_size, original.st_size)
            self.assertEqual(profile.stat().st_mtime_ns, original.st_mtime_ns)
            self.assertFalse(state.profile_current(profile, "profile-v1"))
            profile.unlink()
            self.assertFalse(state.profile_current(profile, "profile-v1"))
            with self.assertRaises(FileNotFoundError):
                state.record_profile(profile, "profile-v2")
            self.assertFalse(state.profile_current(profile, "profile-v2"))

    def test_in_place_profile_edit_invalidates_even_with_restored_mtime(self):
        from waste_mine_state import MineState

        profile = self.root / "council.json"
        profile.write_text('{"ok":1}', encoding="utf-8")
        with MineState(self.parsed) as state:
            state.record_profile(profile, "profile-v1")
            original = profile.stat()
            profile.write_text("broken!!", encoding="utf-8")
            os.utime(profile, ns=(original.st_atime_ns, original.st_mtime_ns))
            updated = profile.stat()
            self.assertEqual(updated.st_size, original.st_size)
            self.assertEqual(updated.st_mtime_ns, original.st_mtime_ns)
            self.assertFalse(state.profile_current(profile, "profile-v1"))

    def test_nonregular_profiles_cannot_be_recorded_or_used(self):
        from waste_mine_state import MineState

        profile = self.root / "council.json"
        profile.write_text("{}", encoding="utf-8")
        with MineState(self.parsed) as state:
            state.record_profile(profile, "key")
            target = profile.rename(self.root / "target.json")
            profile.symlink_to(target)
            self.assertFalse(state.profile_current(profile, "key"))
            with self.assertRaises(ValueError):
                state.record_profile(profile, "key")
            profile.unlink()
            profile.mkdir()
            self.assertFalse(state.profile_current(profile, "key"))
            with self.assertRaises(ValueError):
                state.record_profile(profile, "key")


class FingerprintTests(unittest.TestCase):
    def test_fingerprint_is_canonical_sha256(self):
        from hashlib import sha256

        from waste_mine_state import fingerprint

        value = {"b": {"second": True, "first": None}, "a": ["café", 1]}
        reordered = {"a": ["café", 1], "b": {"first": None, "second": True}}
        canonical = '{"a":["café",1],"b":{"first":null,"second":true}}'
        self.assertEqual(fingerprint(value), sha256(canonical.encode("utf-8")).hexdigest())
        self.assertEqual(fingerprint(value), fingerprint(reordered))
        self.assertNotEqual(fingerprint(["1", 1]), fingerprint([1, "1"]))
        self.assertNotEqual(fingerprint(True), fingerprint(1))

    def test_fingerprint_rejects_non_json_values(self):
        from waste_mine_state import fingerprint

        with self.assertRaises(ValueError):
            fingerprint(float("nan"))
        with self.assertRaises(TypeError):
            fingerprint({"path": Path("synthetic")})


if __name__ == "__main__":
    unittest.main()

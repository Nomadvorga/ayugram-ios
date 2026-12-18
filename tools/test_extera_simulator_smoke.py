from copy import deepcopy
import hashlib
from pathlib import Path
import tempfile
import unittest
from unittest.mock import Mock, patch

from extera_simulator_smoke import Smoke, feature_catalog, select_device, special_catalog, verify_action_menus, verify_behavior, verify_chat_headers, verify_composer, verify_features, verify_inventory, verify_load, verify_local_scan, verify_manager, verify_picker_peek, verify_qr_sheets


class FeatureProbeTests(unittest.TestCase):
    def test_capture_waits_for_slow_start_but_rejects_exit_and_timeout(self):
        with tempfile.TemporaryDirectory() as directory:
            smoke = Mock(output=Path(directory), device='synthetic-device')
            process = smoke.start_process.return_value
            process.poll.return_value = None
            log = smoke.output / 'manager.log'
            log.write_text('')
            sleeps = 0

            def advance(_):
                nonlocal sleeps
                sleeps += 1
                if sleeps == 3:
                    log.write_text('Recording started\n')

            with patch('extera_simulator_smoke.time.monotonic', side_effect=[0, 31, 61, 91]), \
                    patch('extera_simulator_smoke.time.sleep', side_effect=advance):
                Smoke.start_recording(smoke, 'manager')
            self.assertIs(smoke.recording, process)
            self.assertEqual(sleeps, 3)
            for exited, times, message in ((0, [0], 'exited'), (None, [0, 121], '120 seconds')):
                log.write_text('')
                process.poll.return_value = exited
                with self.subTest(message=message), \
                        patch('extera_simulator_smoke.time.monotonic', side_effect=times), \
                        self.assertRaisesRegex(RuntimeError, message):
                    Smoke.start_recording(smoke, 'manager')

    def test_qr_requires_each_appearance_content_raster_bounds_and_markers(self):
        rows = [dict(dark=dark, details=details, pixels=728, card=[0, 400, 402, 474],
                     code=[91, 480, 220, 220], presentation_duration=0.35,
                     opened_at=1, settled_at=2, close_at=2, closed_at=2.3)
                for dark in (False, True) for details in (True, False)]
        verify_qr_sheets(dict(phase='done', qrSheets=rows))
        for change in ('missing', 'duplicate', 'flags', 'raster', 'resized', 'offcentre', 'clipped', 'nan', 'markers',
                       'duration_missing', 'duration_fallback', 'duration_nan', 'duration_bool'):
            bad = deepcopy(rows)
            if change == 'missing':
                bad.pop()
            elif change == 'duplicate':
                bad[1] = bad[0]
            elif change == 'flags':
                bad[0]['dark'] = 0
            elif change == 'raster':
                bad[0]['pixels'] = 0
            elif change == 'resized':
                bad[0]['code'][2] = 219
            elif change == 'offcentre':
                bad[0]['code'][0] += 2
            elif change == 'clipped':
                bad[0]['code'][1] = 399
            elif change == 'nan':
                bad[0]['card'][0] = float('nan')
            elif change == 'markers':
                bad[0]['closed_at'] = 1.5
            elif change == 'duration_missing':
                bad[0].pop('presentation_duration')
            elif change == 'duration_fallback':
                bad[0]['presentation_duration'] = 0.5
            elif change == 'duration_nan':
                bad[0]['presentation_duration'] = float('nan')
            else:
                bad[0]['presentation_duration'] = True
            with self.subTest(change=change), self.assertRaises(RuntimeError):
                verify_qr_sheets(dict(phase='done', qrSheets=bad))
        with self.assertRaises(RuntimeError):
            verify_qr_sheets(dict(phase='failed', qrSheets=rows))

    def test_search_requires_all_results_background_work_and_release(self):
        scan = dict(rows=20000, batches=313, ordered=1, released=1, cancelled=1, background=1,
                    elapsedMs=350, ticks=39, maxGapUs=14500)
        verify_local_scan(scan)
        for key in scan:
            with self.subTest(key=key), self.assertRaises(RuntimeError):
                verify_local_scan({**scan, key: 0})
        with self.assertRaises(RuntimeError):
            verify_local_scan(dict(scan, rows=100))

    def test_behavior_requires_specific_versions_and_true_results(self):
        pins = sorted(digest for name, digest in feature_catalog() if name == 'custom_fab')
        expected = {'appearance': {'custom_fab': pins[0]}}
        rows = [dict(id=name, sha256=digest, result='passed') for name, digest in sorted(special_catalog())]
        report = dict(specialAdapters=rows, behavior={'appearance': {'custom_fab': True}})
        self.assertEqual(verify_behavior(report, expected)[0]['sha256'], pins[0])
        for bad in ({}, {'custom_fab': 1}, {'custom_fab': False}, {'custom_fab': True, 'extra': True}):
            with self.assertRaises(RuntimeError):
                verify_behavior(dict(report, behavior={'appearance': bad}), expected)
        with self.assertRaises(RuntimeError):
            verify_behavior(report, {'appearance': {'custom_fab': '0' * 64}})
        rows[0]['sha256'] = rows[-1]['sha256']
        with self.assertRaises(RuntimeError):
            verify_behavior(report, expected)

    def test_empty_manager_cannot_pass_by_scrolling(self):
        report = dict(scrolled=True, returned=True)
        with self.assertRaises(RuntimeError):
            verify_manager(report)
        for counts in ([0] * 4, [1, 3, 0, 1], [1, 3, 3, 2]):
            with self.assertRaises(RuntimeError):
                verify_manager(dict(report, managerCards=counts))
        verify_manager(dict(report, managerCards=[1, 3, 3, 1]))

    def test_header_rejects_overlaps_wrong_hits_stale_buttons_and_shift(self):
        def state(width, dark, selected=False):
            diameter = {(320, False): 10, (320, True): 40, (402, False): 38, (402, True): 30}[width, dark]
            buttons = [[width - 96, 10, 80, 44]] if selected else [[width - 104, 10, 44, 44], [width - 60, 10, 44, 44]]
            return dict(frames=[[16, 10, 44, 44], [70, 2, width - 184, 60], *buttons],
                        avatar=[] if selected else [width - 82 - diameter / 2, 32 - diameter / 2, diameter, diameter],
                        hits=[True] * (3 * len(buttons)), removed=True, truncated=True, settled=True)
        rows = [dict(width=w, dark=d, before=state(w, d), selection=state(w, d, True), after=state(w, d))
                for w in (320, 402) for d in (False, True)]
        verify_chat_headers(rows)
        for change in ('overlap', 'hit', 'stale', 'shift', 'duplicate', 'clipped', 'title', 'center', 'diameter', 'animating', 'undersized'):
            bad = deepcopy(rows)
            if change == 'overlap':
                bad[0]['before']['frames'][2][0] += 1
            elif change == 'hit':
                bad[1]['after']['hits'][3] = False
            elif change == 'stale':
                bad[2]['selection']['removed'] = False
            elif change == 'shift':
                bad[3]['after']['frames'][1][0] += 1
            elif change == 'duplicate':
                bad[1] = rows[0]
            elif change == 'clipped':
                bad[2]['selection']['frames'][-1][1] = 21
            elif change == 'center':
                bad[0]['after']['avatar'][0] += 1
            elif change == 'diameter':
                bad[1]['before']['avatar'][2] = 38
            elif change == 'animating':
                bad[0]['selection']['settled'] = False
            elif change == 'undersized':
                bad[0]['selection']['frames'][-1][3] = 43.991917836127826
            else:
                bad[0]['selection']['truncated'] = False
            with self.subTest(change=change), self.assertRaises(RuntimeError):
                verify_chat_headers(bad)

    def test_exit_preserves_last_phase_and_original_error(self):
        with tempfile.TemporaryDirectory() as directory:
            smoke = Mock(output=Path(directory))
            smoke.verify_alive.side_effect = RuntimeError('app exited')
            source = smoke.output / 'probe.json'
            saved = smoke.output / 'import.json'
            saved.write_text('{"phase":"prepare"}')
            for payload in ('{"phase":"loadProbe"}', '{', '{}', 'null', '{"phase":false}', '{"phase":" "}', None):
                if payload is None:
                    source.unlink()
                else:
                    source.write_text(payload)
                with self.assertRaisesRegex(RuntimeError, 'app exited'):
                    Smoke.wait_for_probe(smoke, 'import', source)
                self.assertEqual(saved.read_text(), '{"phase":"loadProbe"}')

    def test_picker_requires_both_modes_geometry_hits_and_release(self):
        checks = {f'{mode}.{stage}': True for mode in ('automatic', 'manual') for stage in (
            'previousReleased', 'gridHit', 'fullWindow', 'previewHit', 'removed', 'restoredGridHit', 'checkmarkUnchanged')}
        checks.update({'manual.persistsAfterRelease': True, 'released': True})
        verify_picker_peek(checks)
        for key in checks:
            for value in (False, 1, None):
                bad = dict(checks)
                if value is None:
                    del bad[key]
                else:
                    bad[key] = value
                with self.subTest(key=key, value=value), self.assertRaisesRegex(RuntimeError, key):
                    verify_picker_peek(bad)
        for invalid in (None, [], True):
            with self.subTest(invalid=invalid), self.assertRaises(RuntimeError):
                verify_picker_peek(invalid)

    def test_swapped_routes_with_unchanged_counts(self):
        report = dict(ids=['beta', 'alpha'], native=['alpha'], blocked=['beta'])
        expected = {key: (len(ids), hashlib.sha256('\n'.join(sorted(ids)).encode()).hexdigest())
                    for key, ids in report.items()}
        report['ids'].reverse()
        verify_inventory(report, expected)
        report['native'], report['blocked'] = report['blocked'], report['native']
        with self.assertRaisesRegex(RuntimeError, 'native'):
            verify_inventory(report, expected)
        report['native'] = ['alpha']
        with self.assertRaisesRegex(RuntimeError, 'blocked'):
            verify_inventory(report, expected)

    def test_composer_requires_both_link_and_code_after_styling(self):
        checks = dict(shortcuts=True, link=True, code=True, quote=True, bold=True, disabled=True, remap=True, barcode=True, preview=True)
        verify_composer(checks)
        del checks['code']
        checks['link'] = False
        with self.assertRaisesRegex(RuntimeError, 'link, code'):
            verify_composer(checks)

    def test_action_menus_require_current_screen_and_cleanup(self):
        checks = dict(chatRows=True, profileRows=True, chatTap=True, profileHold=True, foreignRow=True,
                      dismissed=True, changedChat=True, unloaded=True)
        verify_action_menus(checks)
        checks['changedChat'] = 1
        del checks['unloaded']
        with self.assertRaisesRegex(RuntimeError, 'changedChat, unloaded'):
            verify_action_menus(checks)

    def test_load_requires_settings_for_every_active_owner(self):
        samples = [dict(active=n, verified=n, addMs=12, readMs=8) for n in (10, 50, 100, 192)]
        verify_load(samples)
        samples[-1]['verified'] -= 1
        with self.assertRaisesRegex(RuntimeError, 'isolated settings'):
            verify_load(samples)

    def setUp(self):
        self.rows = [dict(id=name, sha256=digest, result='settings', fields='mode') for name, digest in sorted(feature_catalog())]
        for row in self.rows[233:]:
            row.update(result='lifecycle', fields='')
        self.digest = hashlib.sha256('\n'.join(f"{r['id']}:{r['sha256']}:{r['fields']}" for r in self.rows).encode()).hexdigest()

    def test_missing_version_cannot_be_covered_by_another_pin(self):
        verify_features(self.rows, self.digest)
        first, second = [r for r in self.rows if r['id'] == 'custom_fab']
        second['sha256'] = first['sha256']
        with self.assertRaisesRegex(RuntimeError, 'duplicate'):
            verify_features(self.rows)

    def test_failed_stale_write_and_missing_settings_checks(self):
        self.rows[0]['result'] = 'stale'
        with self.assertRaisesRegex(RuntimeError, 'failed'):
            verify_features(self.rows)
        self.rows[0]['result'] = 'settings'
        verify_features(self.rows, self.digest)
        self.rows[232]['result'] = 'lifecycle'
        with self.assertRaisesRegex(RuntimeError, 'coverage'):
            verify_features(self.rows)

    def test_fields_belong_to_each_version_even_at_equal_counts(self):
        verify_features(list(reversed(self.rows)), self.digest)
        self.rows[0]['fields'] = 'other'
        with self.assertRaisesRegex(RuntimeError, 'fields changed'):
            verify_features(self.rows, self.digest)
        self.rows[0]['fields'] = ''
        with self.assertRaisesRegex(RuntimeError, 'unexpected settings fields'):
            verify_features(self.rows, self.digest)


class SelectDeviceTests(unittest.TestCase):
    def setUp(self):
        self.runtime = {
            "identifier": "com.apple.CoreSimulator.SimRuntime.iOS-27-2",
            "version": "27.2",
            "isAvailable": True,
            "supportedDeviceTypes": [],
        }

    def device(self, name):
        return {
            "identifier": f"com.apple.CoreSimulator.SimDeviceType.{name.replace(' ', '-')}",
            "name": name,
            "minRuntimeVersion": (27 << 16) | (2 << 8),
            "maxRuntimeVersion": 0xFFFFFFFF,
        }

    def select(self, names):
        devices = [self.device(name) for name in names]
        self.runtime["supportedDeviceTypes"] = [device["identifier"] for device in devices]
        return select_device([self.runtime], devices, "15.0")[1]["name"]

    def test_prefers_newest_base_model_when_available(self):
        self.assertEqual(
            self.select(["iPhone 17", "iPhone 18 Pro", "iPhone 18 Pro Max", "iPhone 18"]),
            "iPhone 18",
        )

    def test_prefers_pro_over_pro_max_when_base_is_unavailable(self):
        self.assertEqual(
            self.select(["iPhone 18 Pro Max", "iPhone 18 Pro"]),
            "iPhone 18 Pro",
        )

    def test_newer_compatible_generation_precedes_older_base_model(self):
        self.assertEqual(
            self.select(["iPhone 17", "iPhone 18 Pro"]),
            "iPhone 18 Pro",
        )


if __name__ == "__main__":
    unittest.main()

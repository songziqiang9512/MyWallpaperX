"""CI selects real fixture consumers and keeps unknown inputs fail-closed."""
from pathlib import Path
from types import SimpleNamespace
import ast
import subprocess
import sys
import unittest

ROOT = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(ROOT / 'script'))
import verify_scene_change as verify
import run_scene_tests as runner
from script.web.web_wallpaper_benchmark import load_sample_matrix


class CIReleaseRoutingTests(unittest.TestCase):
    def test_screen_saver_sources_require_a_build(self):
        registry = verify.load_registry()
        paths = ['ScreenSaverSources/Native/SystemWallpaperRuntime.swift', 'ScreenSaverSources/Info.plist']
        for phase in ('checkpoint', 'integration'):
            for path in paths:
                with self.subTest(phase=phase, path=path):
                    args = SimpleNamespace(base='HEAD', phase=phase, test_scope='changed', ci=True,
                                           sample_id=[], matrix_tier=None, skip_runtime=False,
                                           app=Path('/usr/bin/true'), sample_root=None, output_dir=None)
                    gates, _ = verify.build_plan([path], args, registry)
                    self.assertIn('build-verify', [gate.gate_id for gate in gates])
        source = paths[0]
        report = verify.product_test_mapping([source], registry, ['test_screen_saver_integration'])
        self.assertEqual(report['product_paths'], [source])
        self.assertEqual(report['mapped_paths'], [source])

    def test_changed_fixture_selects_its_executable_consumer(self):
        registry = verify.load_registry()
        cases = {
            'script/release/sign-steam-helper.sh': 'test_steam_helper_signing',
            'script/build/scene_diagnostic_build.xcconfig': 'test_steam_helper_signing',
            'script/web/playback_process_isolation_benchmark.py': 'test_playback_process_isolation',
            'script/tests/fixtures/scene/SceneAudioSpectrumInputHarness.swift': 'test_scene_audio_spectrum_input',
            'script/tests/fixtures/scene/SceneDefault2DCameraInputChecks.swift': 'test_scene_default_2d_camera_inputs',
            'script/tests/fixtures/scene/model/SceneNamedModelShadowOrderedHarness.swift': 'test_scene_spot_model_shadow',
            'script/tests/fixtures/scene/particles/SceneParticleCameraRenderingHarness.swift': 'test_scene_particle_rendering',
            'script/tests/fixtures/scene/graph/SceneDependencyRenderPlanTestSupport.swift': 'test_scene_dependency_render_plan',
            'script/tests/fixtures/scene/script/scene_timeline_combined_cases.py': 'test_scene_timeline_target_compiler',
            'script/tests/fixtures/variant_analysis_v22/multi-seven.json': 'test_scene_persistent_cache_behavior',
            'script/tests/fixtures/web/WebLegacyMediaDemandChecks.js': 'test_web_audio_demand',
        }
        for path, consumer in cases.items():
            with self.subTest(path=path):
                modules, _, _ = verify.mapped_tests([path], registry)
                self.assertIn(consumer, modules)
                self.assertTrue(any((ROOT / 'script/tests').rglob(consumer + '.py')))

    def test_unknown_fixture_is_still_blocked_beside_known_input(self):
        args = SimpleNamespace(base='HEAD', phase='inner', test_scope='changed', ci=True)
        gates, _ = verify.build_plan(
            ['script/release/sign-steam-helper.sh', 'script/tests/fixtures/UnregisteredFutureChecks.swift'],
            args, verify.load_registry())
        blocked = [gate for gate in gates if gate.status == 'blocked']
        self.assertEqual(len(blocked), 1)
        self.assertEqual(blocked[0].gate_id, 'unmapped-change')
        self.assertIn('UnregisteredFutureChecks.swift', blocked[0].unresolved)

    def test_native_app_harness_selects_its_actual_direct_consumers(self):
        modules, _, _ = verify.mapped_tests(['script/tests/support/native_app_harness.py'], verify.load_registry())
        paths = subprocess.check_output(['git', 'ls-files', '-z', '--cached', '--others', '--exclude-standard',
                                         '--', 'script/tests'], cwd=ROOT, text=True).split('\0')
        consumers = set()
        for name in paths:
            path = ROOT / name
            if not path.is_file() or path.suffix != '.py' or not path.name.startswith('test_'):
                continue
            for node in ast.walk(ast.parse(path.read_text())):
                if isinstance(node, ast.ImportFrom) and (
                    (node.module or '').endswith('native_app_harness')
                    or (node.module == 'script.tests' and any(n.name == 'native_app_harness' for n in node.names))
                ):
                    consumers.add(path.stem)
        self.assertTrue(consumers)
        self.assertLessEqual(consumers, modules)

    def test_default_release_scope_includes_signing_and_diagnostic_exclusion(self):
        modules = [p.stem for p in (ROOT / 'script/tests').rglob('test_*.py')]
        selected = runner.discover_modules(modules, scope='release')
        for module in ['test_steam_helper_signing', 'test_release_diagnostic_isolation',
                       'test_ci_release_routing', 'test_screen_saver_integration']:
            self.assertIn(module, selected)

    def test_project_changes_include_release_core_before_publication(self):
        modules, _, _ = verify.mapped_tests(['MyWallpaperX.xcodeproj/project.pbxproj'], verify.load_registry())
        self.assertTrue(runner.RELEASE_MODULES <= modules)

    def test_web_matrix_loads_without_private_sample_or_app(self):
        path = ROOT / 'script/data/web_wallpaper_sample_matrix.json'
        samples, config = load_sample_matrix(path)
        self.assertTrue(samples)
        self.assertEqual(len({sample.id for sample in samples}), len(samples))
        self.assertGreater(config['minimum_sample_duration_seconds'], 0)
        modules, _, _ = verify.mapped_tests([path.relative_to(ROOT).as_posix()], verify.load_registry())
        self.assertIn('test_ci_release_routing', modules)


if __name__ == '__main__':
    unittest.main()

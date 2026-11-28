"""Static and pure-function gates for the AS0 Apple Silicon release contract."""

from importlib.util import module_from_spec, spec_from_file_location
from pathlib import Path
import os
import sys
import subprocess
import textwrap
import unittest
import json
import tempfile
import plistlib
import shutil
import zipfile
from unittest import mock


ROOT = Path(__file__).resolve().parents[3]
VALIDATOR_PATH = ROOT / "script/release/validate_apple_silicon_release.py"


def load_validator():
    spec = spec_from_file_location("validate_apple_silicon_release", VALIDATOR_PATH)
    assert spec and spec.loader
    module = module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


class AppleSiliconReleaseContractTests(unittest.TestCase):
    def test_release_build_strips_products_and_preserves_matching_dsyms(self):
        import ctypes

        workflow = (ROOT / '.github/workflows/build.yml').read_text()
        build_step = workflow.split('      - name: Build app\n', 1)[1].split('      - name:', 1)[0]
        commands = textwrap.dedent(build_step.split('        run: |\n', 1)[1])
        original = plistlib.loads(subprocess.check_output([
            'plutil', '-convert', 'xml1', '-o', '-', str(ROOT / 'MyWallpaperX.xcodeproj/project.pbxproj')]))
        project = original['objects'][original['rootObject']]
        configurations = original['objects'][project['buildConfigurationList']]['buildConfigurations']
        release = next(original['objects'][key]['buildSettings'] for key in configurations
                       if original['objects'][key]['name'] == 'Release')
        objects = {}

        def add(isa, **fields):
            key = f'{len(objects) + 1:024X}'
            objects[key] = dict(isa=isa, **fields)
            return key

        def configuration(settings):
            release = add('XCBuildConfiguration', name='Release', buildSettings=settings)
            return add('XCConfigurationList', buildConfigurations=[release], defaultConfigurationName='Release')

        with tempfile.TemporaryDirectory(prefix='mwx-release-strip-') as raw:
            root = Path(raw)
            (root / 'fixture.c').write_text(
                '__attribute__((noinline, visibility("default"))) int release_fixture_value(void) { volatile int value = 42; return value; }\n'
                'int main(void) { return release_fixture_value() - 42; }\n')
            source = add('PBXFileReference', path='fixture.c', sourceTree='<group>', lastKnownFileType='sourcecode.c.c')
            targets, products = [], []
            for name, kind, product, settings in [
                ('MyWallpaperX', 'application', 'MyWallpaperX.app', {}),
                ('MyWallpaperXWallpaperDaemon', 'tool', 'MyWallpaperXWallpaperDaemon', {}),
                ('MyWallpaperXSystemWallpaper', 'app-extension', 'MyWallpaperXSystemWallpaper.appex',
                 {'APPLICATION_EXTENSION_API_ONLY': 'YES', 'LD_ENTRY_POINT': '_main'}),
            ]:
                reference = add('PBXFileReference', path=product, sourceTree='BUILT_PRODUCTS_DIR')
                products.append(reference)
                phase = add('PBXSourcesBuildPhase', files=[add('PBXBuildFile', fileRef=source)])
                targets.append(add('PBXNativeTarget', name=name, productName=name, productReference=reference,
                    productType='com.apple.product-type.' + kind, buildPhases=[phase], dependencies=[],
                    buildConfigurationList=configuration(dict(PRODUCT_NAME=name, GENERATE_INFOPLIST_FILE='YES',
                        PRODUCT_BUNDLE_IDENTIFIER='test.mwx.' + name) | settings)))
            objects[targets[0]]['dependencies'] = [add('PBXTargetDependency', target=key) for key in targets[1:]]
            group = add('PBXGroup', sourceTree='<group>', children=[source, *products])
            project = add('PBXProject', mainGroup=group, projectDirPath='', targets=targets,
                buildConfigurationList=configuration({key: release[key] for key in (
                    'ARCHS', 'MACOSX_DEPLOYMENT_TARGET', 'DEBUG_INFORMATION_FORMAT', 'DEAD_CODE_STRIPPING', 'SDKROOT')}))
            fixture = root / 'Fixture.xcodeproj'; fixture.mkdir()
            (fixture / 'project.pbxproj').write_bytes(plistlib.dumps({
                'archiveVersion': '1', 'objectVersion': '56', 'rootObject': project, 'objects': objects}))
            env = os.environ | {'PROJECT_PATH': str(fixture), 'SCHEME': 'MyWallpaperX', 'CONFIGURATION': 'Release',
                'DERIVED_DATA_PATH': str(root / 'derived'), 'MARKETING_VERSION': '1.0', 'BUILD_VERSION': '1'}
            result = subprocess.run(['/bin/bash', '-euo', 'pipefail', '-c', commands], cwd=root, env=env,
                                    capture_output=True, text=True, timeout=90)
            self.assertEqual(result.returncode, 0, result.stdout[-8000:] + result.stderr)
            products = root / 'derived/Build/Products/Release'
            for binary, symbols in [
                (products / 'MyWallpaperX.app/Contents/MacOS/MyWallpaperX', products / 'MyWallpaperX.app.dSYM'),
                (products / 'MyWallpaperXWallpaperDaemon', products / 'MyWallpaperXWallpaperDaemon.dSYM'),
                (products / 'MyWallpaperXSystemWallpaper.appex/Contents/MacOS/MyWallpaperXSystemWallpaper', products / 'MyWallpaperXSystemWallpaper.appex.dSYM'),
            ]:
                with self.subTest(binary=binary.name, symbols=symbols.name):
                    binary_uuid = subprocess.check_output(['dwarfdump', '--uuid', str(binary)], text=True).split()[:3]
                    symbols_uuid = subprocess.check_output(['dwarfdump', '--uuid', str(symbols)], text=True).split()[:3]
                    self.assertEqual(binary_uuid, symbols_uuid)
                    dwarf = subprocess.check_output(['dwarfdump', '--name', 'release_fixture_value', str(symbols)], text=True)
                    self.assertIn('DW_TAG_subprogram', dwarf)
                    names = subprocess.check_output(['nm', '-a', str(binary)], text=True, stderr=subprocess.DEVNULL)
                    self.assertNotIn('fixture.c', names, 'debug map must be removed from shipped binaries')
                    if symbols.name == 'MyWallpaperXSystemWallpaper.appex.dSYM':
                        subprocess.run([str(binary)], check=True, timeout=5)
                    else:
                        self.assertNotIn('_release_fixture_value', names)
                        subprocess.run([str(binary)], check=True, timeout=5)

    def test_workflow_and_permission_gate_use_actual_signed_nested_bundles(self):
        validator = load_validator()
        workflow = (ROOT / '.github/workflows/build.yml').read_text()
        step = workflow.split('      - name: Sign app\n', 1)[1].split('      - name:', 1)[0]
        commands = textwrap.dedent(step.split('        run: |\n', 1)[1])
        with tempfile.TemporaryDirectory(prefix='mwx-real-release-signing-') as raw:
            root = Path(raw)
            binary = root / 'fixture'
            subprocess.run(['xcrun', 'clang', '-x', 'c', '-', '-o', str(binary)],
                           input='int main(void) { return 0; }', text=True, check=True, capture_output=True)
            products = root / 'products'
            app = products / 'Build/Products/Release/MyWallpaperX.app'

            def bundle(path, executable, package):
                info = path / 'Contents/Info.plist'
                info.parent.mkdir(parents=True, exist_ok=True)
                info.write_bytes(plistlib.dumps({'CFBundleIdentifier': f'test.mwx.{executable}',
                    'CFBundleExecutable': executable, 'CFBundlePackageType': package}))
                target = path / 'Contents/MacOS' / executable
                target.parent.mkdir()
                shutil.copy2(binary, target)

            bundle(app, 'MyWallpaperX', 'APPL')
            bundle(app / validator.SCREEN_SAVER_BUNDLE, 'MyWallpaperXSystemWallpaper', 'XPC!')
            for relative in validator.REQUIRED_BUNDLE_EXECUTABLES:
                target = app / relative
                target.parent.mkdir(parents=True, exist_ok=True)
                shutil.copy2(binary, target)
            helper_runtime = app / 'Contents/Resources/SteamService/libcoreclr.dylib'
            shutil.copy2(binary, helper_runtime)
            framework = app / 'Contents/Frameworks/Sparkle.framework'
            sparkle = framework / 'Versions/B'
            (sparkle / 'Resources').mkdir(parents=True)
            (sparkle / 'Resources/Info.plist').write_bytes(plistlib.dumps({
                'CFBundleIdentifier': 'org.sparkle-project.Sparkle', 'CFBundleExecutable': 'Sparkle',
                'CFBundlePackageType': 'FMWK', 'CFBundleShortVersionString': '2.10.1'}))
            shutil.copy2(binary, sparkle / 'Sparkle')
            (framework / 'Versions/Current').symlink_to('B')
            for name in ('Sparkle', 'Resources'):
                (framework / name).symlink_to(f'Versions/Current/{name}')
            for relative, expected in validator.SPARKLE_SIGNED_ENTITLEMENTS.items():
                target = sparkle / relative
                if target.suffix in ('.xpc', '.app'):
                    bundle(target, target.stem, 'XPC!' if target.suffix == '.xpc' else 'APPL')
                else:
                    shutil.copy2(binary, target)
                entitlements = root / 'stock.plist'
                entitlements.write_bytes(plistlib.dumps(expected))
                subprocess.run(['codesign', '--force', '--sign', '-', '--timestamp=none',
                                '--entitlements', str(entitlements), str(target)],
                               check=True, capture_output=True)
            env = os.environ | {'DERIVED_DATA_PATH': str(products), 'CONFIGURATION': 'Release',
                                'APP_NAME': 'MyWallpaperX', 'DEVELOPER_ID_APPLICATION': '-'}
            subprocess.run(['/bin/bash', '-eu', '-c', commands], cwd=ROOT, env=env,
                           check=True, capture_output=True, text=True)
            # Ad-hoc signing tests actual entitlement/inside-out behavior only;
            # Developer ID, timestamp and Team ID remain separate mandatory gates.
            validator.validate_codesign(app)
            entitlements.write_bytes(plistlib.dumps({'com.apple.security.app-sandbox': True}))
            downloader = sparkle / 'XPCServices/Downloader.xpc'
            subprocess.run(['codesign', '--force', '--sign', '-', '--timestamp=none',
                            '--entitlements', str(entitlements), str(downloader)],
                           check=True, capture_output=True)
            # Reseal the parents so rejection proves the permission audit,
            # rather than only detecting an invalid nested-code seal.
            subprocess.run(['/bin/bash', '-eu', '-c', commands], cwd=ROOT, env=env,
                           check=True, capture_output=True, text=True)
            with self.assertRaisesRegex(RuntimeError, 'Unexpected Sparkle signed entitlements'):
                validator.validate_codesign(app)

    def test_release_workflow_signs_media_observer_before_the_outer_app(self):
        workflow = (ROOT / ".github/workflows/build.yml").read_text()
        sign_step = workflow.split("      - name: Sign app\n", 1)[1].split("      - name:", 1)[0]
        commands = textwrap.dedent(sign_step.split("        run: |\n", 1)[1])
        with tempfile.TemporaryDirectory(prefix="mwx-release-signing-") as temporary:
            root = Path(temporary)
            app = root / "products/Build/Products/Release/MyWallpaperX.app"
            observer = app / "Contents/Resources/SceneMediaObserver/SceneMediaObserver.dylib"
            observer.parent.mkdir(parents=True)
            observer.write_bytes(b"observer fixture")
            tools = root / "tools"
            tools.mkdir()
            log = root / "codesign.jsonl"
            codesign = tools / "codesign"
            codesign.write_text(
                "#!/usr/bin/env python3\nimport json, os, sys\n"
                "with open(os.environ['MWX_CODESIGN_LOG'], 'a') as log:\n"
                "    log.write(json.dumps(sys.argv[1:]) + '\\n')\n"
            )
            codesign.chmod(0o755)
            scripts = root / "script/release"
            scripts.mkdir(parents=True)
            (scripts / "sign-steam-helper.sh").write_text(
                '#!/bin/bash\ncodesign --force --timestamp --options runtime --sign "$2" "$1/SteamService"\n'
            )
            env = os.environ.copy()
            identity = "Developer ID Application: Test (TEST)"
            env.update(PATH=str(tools) + os.pathsep + env["PATH"],
                       MWX_CODESIGN_LOG=str(log), DERIVED_DATA_PATH=str(root / "products"),
                       CONFIGURATION="Release", APP_NAME="MyWallpaperX", DEVELOPER_ID_APPLICATION=identity)
            result = subprocess.run(["/bin/bash", "-eu", "-c", commands], cwd=root, env=env,
                                    capture_output=True, text=True, timeout=15)
            self.assertEqual(result.returncode, 0, result.stderr)
            calls = [json.loads(line) for line in log.read_text().splitlines()]
            self.assertFalse(any("--verify" in call for call in calls),
                             "the following final validator owns signature verification")
            signatures = [call for call in calls if "--sign" in call]
            signed_paths = [call[-1] for call in signatures]
            self.assertIn(str(observer), signed_paths, "the unsigned build's observer must be distribution-signed")
            self.assertLess(signed_paths.index(str(observer)), signed_paths.index(str(app)))
            observer_call = signatures[signed_paths.index(str(observer))]
            self.assertIn("--timestamp", observer_call)
            self.assertEqual(observer_call[observer_call.index("--options") + 1], "runtime")
            self.assertEqual(observer_call[observer_call.index("--sign") + 1], identity)
            self.assertTrue(all("--deep" not in call for call in signatures))
            saver = app / "Contents/Extensions/MyWallpaperXSystemWallpaper.appex"
            for name in ("glslang", "spirv-cross"):
                app_helper = str(app / "Contents/Helpers" / name)
                self.assertIn(app_helper, signed_paths)
                helper_call = signatures[signed_paths.index(app_helper)]
                self.assertIn("--timestamp", helper_call)
                self.assertEqual(helper_call[helper_call.index("--options") + 1], "runtime")
            self.assertFalse(any(path.startswith(str(saver / "Contents/Helpers")) for path in signed_paths))
            self.assertLess(signed_paths.index(str(saver)), signed_paths.index(str(app)))
            saver_call = signatures[signed_paths.index(str(saver))]
            self.assertEqual(saver_call[saver_call.index("--entitlements") + 1], "ScreenSaverSources/ScreenSaver.entitlements")
            self.assertNotIn("--preserve-metadata=entitlements", saver_call)
            app_call = signatures[signed_paths.index(str(app))]
            self.assertEqual(app_call[app_call.index("--entitlements") + 1],
                             "MyWallpaperX/HardenedRuntime.entitlements")
            with (ROOT / app_call[app_call.index("--entitlements") + 1]).open('rb') as stream:
                self.assertIs(plistlib.load(stream)['com.apple.security.automation.apple-events'], True)


    def test_bundle_rejects_development_residue_but_keeps_licenses(self):
        validator = load_validator()
        with tempfile.TemporaryDirectory() as temporary:
            app = Path(temporary)
            resources = app / "Contents/Resources"
            resources.mkdir(parents=True)
            for name in ("LICENSE", "NOTICE.md"):
                (resources / name).write_bytes((ROOT / name).read_bytes())
            (resources / "QuickJSNG").mkdir()
            (resources / "QuickJSNG/LICENSE").write_bytes(
                (ROOT / "MyWallpaperX/Core/SteamWorkshopScene/Systems/Script/QuickJSNG/LICENSE").read_bytes())
            validator.validate_resource_hygiene(app)
            for name in ("session.source", "sess_abc.json", "SteamService.pdb", "README.md",
                         "AGENTS.md", "CLAUDE.md", ".DS_Store", "QuickJSNG/AGENTS.md"):
                path = resources / name
                path.write_text("fixture")
                with self.assertRaises(RuntimeError):
                    validator.validate_resource_hygiene(app)
                path.unlink()

    def test_bundle_rejects_missing_or_stale_project_license_material(self):
        validator = load_validator()
        with tempfile.TemporaryDirectory() as temporary:
            app = Path(temporary)
            resources = app / "Contents/Resources"
            resources.mkdir(parents=True)
            for name in ("LICENSE", "NOTICE.md"):
                (resources / name).write_bytes((ROOT / name).read_bytes())
            (resources / "QuickJSNG").mkdir()
            (resources / "QuickJSNG/LICENSE").write_bytes(
                (ROOT / "MyWallpaperX/Core/SteamWorkshopScene/Systems/Script/QuickJSNG/LICENSE").read_bytes())
            validator.validate_resource_hygiene(app)
            for name in ("LICENSE", "NOTICE.md", "QuickJSNG/LICENSE"):
                path = resources / name
                expected = path.read_bytes()
                for content in (None, b"", b"outdated license material"):
                    with self.subTest(name=name, content=content):
                        if content is None:
                            path.unlink()
                        else:
                            path.write_bytes(content)
                        with self.assertRaisesRegex(RuntimeError, name):
                            validator.validate_resource_hygiene(app)
                        path.write_bytes(expected)

    def test_helper_is_required_self_contained_and_embedded_by_xcode(self):
        validator = load_validator()
        self.assertIn(Path("Contents/Resources/SteamService/SteamService"), validator.REQUIRED_BUNDLE_EXECUTABLES)
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            with self.assertRaises(RuntimeError):
                validator.validate_steam_helper(root)
            for name in ("SteamService", "SteamService.dll", "SteamKit2.dll", "libhostfxr.dylib",
                         "libhostpolicy.dylib", "libcoreclr.dylib", "System.Private.CoreLib.dll", "NOTICE.md"):
                (root / name).write_bytes(b"fixture")
            (root / "licenses").mkdir()
            (root / "licenses/SteamKit2-LGPL-2.1.txt").write_text("fixture")
            config = root / "SteamService.runtimeconfig.json"
            config.write_text(json.dumps({"runtimeOptions": {"framework": {"name": "Microsoft.NETCore.App"}}}))
            with self.assertRaises(RuntimeError):
                validator.validate_steam_helper(root)
            config.write_text(json.dumps({"runtimeOptions": {"includedFrameworks": [{"name": "Microsoft.NETCore.App"}]}}))
            validator.validate_steam_helper(root)
        project = (ROOT / "MyWallpaperX.xcodeproj/project.pbxproj").read_text()
        self.assertIn("script/release/publish-steam-helper.sh", project)
        self.assertIn("script/release/sign-steam-helper.sh", (ROOT / ".github/workflows/build.yml").read_text())
        publish = (ROOT / "script/release/publish-steam-helper.sh").read_text()
        self.assertIn("-p:TargetName=SteamService", publish)
    def test_project_and_release_workflow_freeze_arm64(self):
        project = (ROOT / "MyWallpaperX.xcodeproj/project.pbxproj").read_text()
        workflow = (ROOT / ".github/workflows/build.yml").read_text()
        self.assertEqual(project.count("ARCHS = arm64;"), 2)
        self.assertNotIn("MACOSX_DEPLOYMENT_TARGET = 26.2", project)
        self.assertIn("ARCHS=arm64", workflow)
        self.assertIn("ONLY_ACTIVE_ARCH=NO", workflow)
        self.assertIn("script/release/validate_apple_silicon_release.py", workflow)
        self.assertNotIn("arm64e", project + workflow)
        self.assertNotIn("-mcpu=native", project + workflow)

    def test_validator_parses_effective_settings_and_dependencies(self):
        validator = load_validator()
        settings = validator.parse_build_settings(
            "    ARCHS = arm64\n"
            "    MACOSX_DEPLOYMENT_TARGET = 26.0\n"
            "ignored\n"
        )
        self.assertEqual(settings["ARCHS"], "arm64")
        self.assertEqual(settings["MACOSX_DEPLOYMENT_TARGET"], "26.0")
        dependencies = validator.dependency_names(
            "/tmp/tool:\n"
            "\t@rpath/Thing.framework/Thing (compatibility version 1.0.0)\n"
            "\t/System/Library/Frameworks/AppKit.framework/AppKit (compatibility version 45.0.0)\n"
        )
        self.assertEqual(
            dependencies,
            ["@rpath/Thing.framework/Thing", "/System/Library/Frameworks/AppKit.framework/AppKit"],
        )
        rpaths = validator.rpath_names(
            "Load command 1\n"
            "          cmd LC_RPATH\n"
            "      cmdsize 48\n"
            "         path @executable_path/../Frameworks (offset 12)\n"
        )
        self.assertEqual(rpaths, ["@executable_path/../Frameworks"])

    def test_validator_distinguishes_owned_and_third_party_bundle_code(self):
        validator = load_validator()
        self.assertFalse(validator.is_third_party(Path("Contents/MacOS/MyWallpaperX")))
        self.assertFalse(
            validator.is_third_party(Path("Contents/Helpers/MyWallpaperXWallpaperDaemon"))
        )
        self.assertTrue(validator.is_third_party(Path("Contents/Helpers/glslang")))
        self.assertTrue(validator.is_third_party(Path("Contents/Helpers/spirv-cross")))
        self.assertFalse(validator.is_third_party(
            validator.SCREEN_SAVER_BUNDLE / "Contents/MacOS/MyWallpaperXSystemWallpaper"))
        self.assertTrue(
            validator.is_third_party(
                Path("Contents/Frameworks/Sparkle.framework/Versions/B/Sparkle")
            )
        )


    def test_signed_permission_audit_rejects_missing_permissions_and_wrong_identity(self):
        validator = load_validator()
        with tempfile.TemporaryDirectory() as temporary:
            app = Path(temporary) / 'Test.app'
            for relative in validator.REQUIRED_BUNDLE_EXECUTABLES:
                path = app / relative
                path.parent.mkdir(parents=True, exist_ok=True)
                path.write_bytes(b'\xcf\xfa\xed\xfe' + b'fixture')
                path.chmod(0o755)
            sparkle = app / 'Contents/Frameworks/Sparkle.framework/Versions/B'
            metadata = sparkle / 'Resources/Info.plist'
            metadata.parent.mkdir(parents=True)
            metadata.write_bytes(plistlib.dumps({'CFBundleShortVersionString': '2.10.1'}))
            permissions = {
                str(app): {'com.apple.security.automation.apple-events': True, 'com.apple.security.application-groups': ['TEAM.MWX']},
                str(app / 'Contents/Resources/SteamService/SteamService'): {'com.apple.security.cs.allow-jit': True},
                str(app / validator.SCREEN_SAVER_BUNDLE): {'com.apple.security.app-sandbox': True, 'com.apple.security.application-groups': ['TEAM.MWX']},
            }
            for relative, expected in validator.SPARKLE_SIGNED_ENTITLEMENTS.items():
                target = sparkle / relative
                target.parent.mkdir(parents=True, exist_ok=True)
                target.touch()
                permissions[str(target)] = dict(expected)
            details = ('Authority=Developer ID Application: Fixture (TEAM)\n'
                       'TeamIdentifier=TEAM\nCodeDirectory v=20500 flags=0x10000(runtime)\nTimestamp=fixture\n')
            calls = []
            def invoke(command, **kwargs):
                calls.append((command, kwargs))
                if command[0] == 'file': return 'Mach-O arm64 executable'
                if '--entitlements' in command:
                    return plistlib.dumps(permissions[command[-1]]).decode()
                if '--display' in command: return details
                return ''
            with mock.patch.object(validator, 'run_checked', side_effect=invoke):
                validator.validate_codesign(app, 'TEAM')
                for path in (str(app), str(app / 'Contents/Resources/SteamService/SteamService')):
                    values = permissions[path]
                    key = next(iter(values))
                    values[key] = False
                    with self.subTest(path=path), self.assertRaisesRegex(RuntimeError, 'Required signed entitlement'):
                        validator.validate_codesign(app, 'TEAM')
                    values[key] = True
                permissions[str(app)]['com.apple.security.get-task-allow'] = True
                with self.assertRaisesRegex(RuntimeError, 'Development debugging'):
                    validator.validate_codesign(app, 'TEAM')
                del permissions[str(app)]['com.apple.security.get-task-allow']
                saver = str(app / validator.SCREEN_SAVER_BUNDLE)
                for key in ('com.apple.security.network.client', 'com.apple.security.get-task-allow',
                            'com.apple.security.cs.allow-jit', 'com.apple.security.automation.apple-events'):
                    permissions[saver] = {'com.apple.security.app-sandbox': True, 'com.apple.security.application-groups': ['TEAM.MWX'], key: True}
                    with self.subTest(saver_entitlement=key), self.assertRaisesRegex(
                            RuntimeError, 'Unexpected ScreenSaver signed entitlements'):
                        validator.validate_codesign(app, 'TEAM')
                permissions[saver] = {'com.apple.security.app-sandbox': True, 'com.apple.security.application-groups': ['TEAM.MWX']}
                # Compare stock claims exactly; reject injected App privileges,
                # debugging and accidental sandboxing alike.
                for relative, expected in validator.SPARKLE_SIGNED_ENTITLEMENTS.items():
                    for key in ('com.apple.security.app-sandbox', 'com.apple.security.get-task-allow',
                                'com.apple.security.cs.allow-jit', 'unexpected-entitlement'):
                        target = str(sparkle / relative)
                        permissions[target] = expected | {key: True}
                        with self.subTest(target=target, key=key), self.assertRaisesRegex(
                                RuntimeError, 'Unexpected Sparkle signed entitlements'):
                            validator.validate_codesign(app, 'TEAM')
                        permissions[target] = dict(expected)
                autoupdate = str(sparkle / 'Autoupdate')
                permissions[autoupdate] = {}
                with self.assertRaisesRegex(RuntimeError, 'Unexpected Sparkle signed entitlements'):
                    validator.validate_codesign(app, 'TEAM')
                permissions[autoupdate] = dict(validator.SPARKLE_SIGNED_ENTITLEMENTS['Autoupdate'])
                metadata.write_bytes(plistlib.dumps({'CFBundleShortVersionString': '2.10.0'}))
                with self.assertRaisesRegex(RuntimeError, 'Sparkle version changed'):
                    validator.validate_codesign(app, 'TEAM')
                metadata.write_bytes(plistlib.dumps({'CFBundleShortVersionString': '2.10.1'}))
                for invalid in [details.replace('TeamIdentifier=TEAM', 'TeamIdentifier=OTHER'),
                                details.replace('Authority=Developer ID Application:', 'Authority=Apple Development:'),
                                details.replace('(runtime)', '()'), details.replace('Timestamp=fixture', '')]:
                    original = details
                    details = invalid
                    with self.assertRaisesRegex(RuntimeError, 'Incomplete Developer ID signature'):
                        validator.validate_codesign(app, 'TEAM')
                    details = original
            metadata_calls = [kwargs for command, kwargs in calls if '--verbose=4' in command]
            self.assertTrue(metadata_calls)
            self.assertTrue(all(row.get('include_stderr') for row in metadata_calls))

    def test_signature_cli_does_not_repeat_unsigned_preparation(self):
        validator = load_validator()
        with mock.patch.object(sys, 'argv', ['validator', '--app', '/fixture/Test.app',
                                            '--signatures-only', '--expected-team-id', 'TEAM']), \
             mock.patch.object(validator, 'validate_codesign') as signed, \
             mock.patch.object(validator, 'validate_project') as project, \
             mock.patch.object(validator, 'validate_bundle') as bundle:
            self.assertEqual(validator.main(), 0)
            signed.assert_called_once_with(Path('/fixture/Test.app'), 'TEAM')
            project.assert_not_called()
            bundle.assert_not_called()
        with mock.patch.object(sys, 'argv', ['validator', '--app', '/fixture/Test.app', '--signatures-only']):
            with self.assertRaises(SystemExit): validator.main()

    def test_entitlement_reader_uses_the_actual_mach_o_signature(self):
        validator = load_validator()
        with tempfile.TemporaryDirectory(prefix='mwx-signed-permission-') as raw:
            directory = Path(raw)
            binary = directory / 'fixture'
            subprocess.run(['xcrun', 'clang', '-x', 'c', '-', '-o', str(binary)],
                           input='int main(void) { return 0; }', text=True, check=True,
                           capture_output=True)
            entitlement = directory / 'permissions.plist'
            key = 'com.apple.security.automation.apple-events'
            entitlement.write_bytes(plistlib.dumps({key: True}))
            subprocess.run(['codesign', '--force', '--sign', '-', '--timestamp=none',
                            '--entitlements', str(entitlement), str(binary)],
                           check=True, capture_output=True)
            # Editing the source plist cannot alter the already signed claim.
            entitlement.write_bytes(plistlib.dumps({key: False}))
            self.assertIs(validator.signed_entitlements(binary)[key], True)
            subprocess.run(['codesign', '--force', '--sign', '-', '--timestamp=none', str(binary)],
                           check=True, capture_output=True)
            self.assertEqual(validator.signed_entitlements(binary), {})
            subprocess.run(['codesign', '--remove-signature', str(binary)],
                           check=True, capture_output=True)
            with self.assertRaisesRegex(RuntimeError, 'not signed'):
                validator.signed_entitlements(binary)

    def test_sparkle_permission_contract_tracks_the_pinned_distribution(self):
        validator = load_validator()
        package = ROOT / 'MyWallpaperX.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved'
        pins = json.loads(package.read_text())['pins']
        sparkle = next(pin for pin in pins if pin['identity'] == 'sparkle')
        self.assertEqual(validator.SPARKLE_RELEASE_VERSION, sparkle['state']['version'])

    def test_entitlement_reader_rejects_invalid_metadata_on_verified_code(self):
        validator = load_validator()
        for output in ('not plist', plistlib.dumps(['unexpected']).decode()):
            with self.subTest(output=output), mock.patch.object(
                    validator, 'run_checked', side_effect=['', output]):
                with self.assertRaisesRegex(RuntimeError, 'Signed entitlements are'):
                    validator.signed_entitlements(Path('/fixture/binary'))

    def test_symbols_archive_contains_app_daemon_saver_and_rejects_missing_symbols(self):
        workflow = (ROOT / '.github/workflows/build.yml').read_text()
        step = workflow.split('      - name: Archive release artifacts\n', 1)[1].split('      - name:', 1)[0]
        commands = textwrap.dedent(step.split('        run: |\n', 1)[1])
        all_names = ['MyWallpaperX.app.dSYM', 'MyWallpaperXWallpaperDaemon.dSYM', 'MyWallpaperXSystemWallpaper.appex.dSYM']
        for missing in [None, *all_names]:
            with self.subTest(missing=missing), tempfile.TemporaryDirectory() as raw:
                directory = Path(raw)
                products = directory / 'derived/Build/Products/Release'
                names = [name for name in all_names if name != missing]
                for name in names:
                    dwarf = products / name / 'Contents/Resources/DWARF'
                    dwarf.mkdir(parents=True)
                    (dwarf / 'symbol').write_text(name)
                dist = directory / 'dist'; dist.mkdir()
                (dist / 'package.dmg').write_bytes(b'dmg fixture')
                env = os.environ.copy()
                env.update(DERIVED_DATA_PATH=str(directory / 'derived'), CONFIGURATION='Release',
                           DIST_DIR=str(dist), PACKAGE_NAME='package', APP_NAME='MyWallpaperX',
                           RUNNER_TEMP=str(directory))
                result = subprocess.run(['/bin/bash', '-euo', 'pipefail', '-c', commands], env=env,
                                        capture_output=True, text=True)
                archive = dist / 'package.dSYM.zip'
                if missing is None:
                    self.assertEqual(result.returncode, 0, result.stderr)
                    with zipfile.ZipFile(archive) as zipped:
                        files = zipped.namelist()
                    for name in names:
                        self.assertTrue(any('/' + name + '/Contents/Resources/DWARF/symbol' in path for path in files))
                else:
                    self.assertNotEqual(result.returncode, 0)
                    self.assertFalse(archive.exists())

    def test_screen_saver_executable_is_required_arm64_only_and_app_helper_policy_is_preserved(self):
        validator = load_validator()
        self.assertIn('MyWallpaperXSystemWallpaper', validator.OWN_TARGETS)
        with tempfile.TemporaryDirectory() as raw:
            app = Path(raw) / 'Test.app'
            for relative in validator.REQUIRED_BUNDLE_EXECUTABLES:
                path = app / relative
                path.parent.mkdir(parents=True, exist_ok=True)
                path.write_bytes(b'fixture')
                path.chmod(0o755)
            saver_executable = validator.SCREEN_SAVER_BUNDLE / 'Contents/MacOS/MyWallpaperXSystemWallpaper'
            app_helpers = (Path('Contents/Helpers/glslang'), Path('Contents/Helpers/spirv-cross'))
            architectures = {path: 'arm64' for path in validator.REQUIRED_BUNDLE_EXECUTABLES}

            def invoke(command, **kwargs):
                if command[0] == 'file': return 'Mach-O fixture'
                if command[0] == 'lipo': return architectures[Path(command[-1]).relative_to(app)]
                return command[-1] + ':\n'

            with mock.patch.object(validator, 'validate_resource_hygiene'), \
                 mock.patch.object(validator, 'validate_steam_helper'), \
                 mock.patch.object(validator, 'validate_screen_saver'), \
                 mock.patch.object(validator, 'run_checked', side_effect=invoke):
                for helper in app_helpers:
                    architectures[helper] = 'x86_64 arm64'
                validator.validate_bundle(app)
                architectures[saver_executable] = 'x86_64 arm64'
                with self.assertRaisesRegex(RuntimeError, 'Owned Mach-O must be arm64-only'):
                    validator.validate_bundle(app)
                architectures[saver_executable] = 'arm64'
                for relative in (saver_executable, *app_helpers):
                    path = app / relative
                    path.unlink()
                    with self.subTest(missing=relative), self.assertRaisesRegex(
                            RuntimeError, 'Required bundled executable is missing'):
                        validator.validate_bundle(app)
                    path.write_bytes(b'fixture')
                    path.chmod(0o755)
                helper = app_helpers[0]
                architectures[helper] = 'x86_64'
                with self.assertRaisesRegex(RuntimeError, 'Third-party Mach-O lacks arm64'):
                    validator.validate_bundle(app)

    def test_video_screen_saver_resources_are_minimal_and_match_app_version(self):
        validator = load_validator()
        with tempfile.TemporaryDirectory() as raw:
            app = Path(raw) / 'Test.app'
            resources = app / 'Contents/Resources'
            resources.mkdir(parents=True)
            version = {'CFBundleShortVersionString': '2.12.0', 'CFBundleVersion': '284'}
            (app / 'Contents/Info.plist').write_bytes(plistlib.dumps(version))
            saver = app / validator.SCREEN_SAVER_BUNDLE
            saver_resources = saver / 'Contents/Resources'
            saver_resources.mkdir(parents=True)
            info = version | {'CFBundleIdentifier': 'com.songziqiang.MyWallpaperX.WallpaperExtension',
                'CFBundleExecutable': 'MyWallpaperXSystemWallpaper', 'CFBundlePackageType': 'XPC!',
                'EXAppExtensionAttributes': {'EXExtensionPointIdentifier': 'com.apple.wallpaper'}, 'LSMinimumSystemVersion': '26.0'}
            metadata = saver / 'Contents/Info.plist'
            metadata.write_bytes(plistlib.dumps(info))
            for name in ('LICENSE', 'NOTICE.md'):
                shutil.copy2(ROOT / name, saver_resources / name)
            validator.validate_screen_saver(app)
            localization = saver_resources / "en.lproj"
            localization.mkdir()
            (localization / "Localizable.strings").write_text("")
            validator.validate_screen_saver(app)
            shutil.rmtree(localization)
            for name in ('LICENSE', 'NOTICE.md'):
                path = saver_resources / name
                expected = path.read_bytes()
                for content in (None, b'', b'stale license material'):
                    if content is None: path.unlink()
                    else: path.write_bytes(content)
                    with self.subTest(license=name, content=content), self.assertRaisesRegex(
                            RuntimeError, 'Project license material is missing or stale'):
                        validator.validate_screen_saver(app)
                    path.write_bytes(expected)
            for name, directory in (
                    ('QuickJSNG', True), ('SceneStockAssets.bundle', True),
                    ('SceneShaderCompilerLicenses.bundle', True), ('WebRuntime.bundle', True),
                    ('default.metallib', False), ('SceneDistanceFog.metalh', False),
                    ('SceneShaderCacheIdentity.json', False), ('thumbnail.png', False), ('thumbnail@2x.png', False)):
                path = saver_resources / name
                if directory: path.mkdir()
                else: path.write_bytes(b'retired engine resource')
                with self.subTest(retired=name), self.assertRaisesRegex(
                        RuntimeError, 'Unexpected Video-only ScreenSaver resource'):
                    validator.validate_screen_saver(app)
                if directory: path.rmdir()
                else: path.unlink()
            helpers = saver / 'Contents/Helpers'
            for name in (None, 'glslang', 'spirv-cross'):
                helpers.mkdir()
                if name is not None: (helpers / name).write_bytes(b'retired shader helper')
                with self.subTest(helper=name), self.assertRaisesRegex(
                        RuntimeError, 'Unexpected Video-only ScreenSaver content'):
                    validator.validate_screen_saver(app)
                shutil.rmtree(helpers)
            for key in ('CFBundleShortVersionString', 'CFBundleVersion'):
                metadata.write_bytes(plistlib.dumps(info | {key: 'different'}))
                with self.subTest(version=key), self.assertRaisesRegex(RuntimeError, 'version differs'):
                    validator.validate_screen_saver(app)
            metadata.write_bytes(plistlib.dumps(info))


if __name__ == "__main__":
    unittest.main()

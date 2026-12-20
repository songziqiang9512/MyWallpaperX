"""M5.4 product Scene control-plane wiring gates."""

from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest


ROOT = Path(__file__).resolve().parents[3]


def client_source() -> str:
    runtime = ROOT / "MyWallpaperX/Core/SteamWorkshopScene/Runtime/IPC"
    return "\n".join(
        (runtime / name).read_text(encoding="utf-8")
        for name in [
            "SceneDaemonClient.swift",
            "SceneDaemonClient+DisplayConfiguration.swift",
            "SceneDaemonClient+Events.swift",
        ]
    )


class SceneDaemonClientWiringTests(unittest.TestCase):
    def test_product_callers_do_not_reach_in_process_scene_host(self) -> None:
        product_callers = [
            "MyWallpaperX/App/AppDelegate.swift",
            "MyWallpaperX/App/MainWindow/MainWindowCoordinator+PlaybackRouting.swift",
            "MyWallpaperX/App/MyWallpaperXApplication.swift",
            "MyWallpaperX/App/StatusBar/StatusBarController.swift",
            "MyWallpaperX/Core/Playback/WallpaperEngine.swift",
            "MyWallpaperX/Core/Playback/WallpaperEngine+PlaybackControl.swift",
            "MyWallpaperX/Modules/SteamWorkshop/Scene/SteamWorkshopService+SceneProperties.swift",
            "MyWallpaperX/Modules/SteamWorkshop/UI/SteamWorkshopSceneInspectionController.swift",
        ]
        for relative_path in product_callers:
            with self.subTest(path=relative_path):
                source = (ROOT / relative_path).read_text(encoding="utf-8")
                self.assertNotIn("SceneDesktopWallpaperHost", source)

    def test_daemon_runtime_explicitly_owns_the_only_product_host(self) -> None:
        runtime_path = (
            ROOT / "MyWallpaperX/Core/SteamWorkshopScene/Runtime/IPC/SceneDaemonRuntime.swift"
        )
        host_path = (
            ROOT / "MyWallpaperX/Core/SteamWorkshopScene/Runtime/Session/SceneDesktopWallpaperHost.swift"
        )
        runtime = runtime_path.read_text(encoding="utf-8")
        host = host_path.read_text(encoding="utf-8")
        self.assertIn("private let host = SceneDesktopWallpaperHost()", runtime)
        self.assertNotIn("SceneDesktopWallpaperHost.shared", runtime)
        self.assertNotIn("static let shared = SceneDesktopWallpaperHost()", host)

    def test_direct_host_evidence_uses_a_debug_owned_instance(self) -> None:
        runner = (
            ROOT / "MyWallpaperX/App/Debug/Scene/DebugScenePlaybackRunner+HostOwnership.swift"
        ).read_text(encoding="utf-8")
        self.assertIn("#if DEBUG", runner)
        self.assertIn("static let runtimeHost = SceneDesktopWallpaperHost()", runner)
        self.assertIn("static func stop()", runner)
        self.assertNotIn("SceneDesktopWallpaperHost.shared", runner)

    def test_control_plane_carries_typed_values_identity_and_texture_bookmark(self) -> None:
        command = (
            ROOT / "MyWallpaperX/Core/PlaybackControl/WallpaperEngineCommand.swift"
        ).read_text(encoding="utf-8")
        client = client_source()
        self.assertIn("[String: SceneUserPropertyValue]", command)
        self.assertIn("bookmarkData: Data?", command)
        self.assertIn("recordID: String", command)
        self.assertIn('"revision": revision', client)
        self.assertIn('"recordID": recordID', client)
        self.assertIn("bookmarkData.base64EncodedString()", client)

    def test_daemon_resolves_and_host_scopes_external_texture_bookmarks(self) -> None:
        runtime = (
            ROOT / "MyWallpaperX/Core/SteamWorkshopScene/Runtime/IPC/SceneDaemonRuntime.swift"
        ).read_text(encoding="utf-8")
        session = ROOT / "MyWallpaperX/Core/SteamWorkshopScene/Runtime/Session"
        launch = (session / "SceneDesktopWallpaperHost+Launch.swift").read_text(encoding="utf-8")
        host = (session / "SceneDesktopWallpaperHost+LiveConsumers.swift").read_text(encoding="utf-8")
        self.assertIn("Self.prepareUserTextures(", launch)
        self.assertIn("resolvingBookmarkData: bookmarkData", runtime)
        self.assertIn("options: [.withSecurityScope]", runtime)
        self.assertIn("options: []", runtime)
        self.assertIn("startAccessingSecurityScopedResource()", host)
        self.assertIn("stopAccessingSecurityScopedResource()", host)

    def test_scene_events_are_request_filtered_before_ui_projection(self) -> None:
        client = client_source()
        # Request/record rejection executes in test_scene_switch_endpoint.
        self.assertIn("pendingIntent.recordID == recordID", client)
        self.assertIn("requestID == activeRequestID", client)
        self.assertIn("restartBackoff.reset()", client)
        self.assertIn("maximumRestartAttempts", client)
        self.assertIn('case "propertyUpdateResult"', client)
        self.assertIn("requestLaunch(request)", client)

    def test_display_topology_has_one_app_to_daemon_control_path(self) -> None:
        client = client_source()
        host = (
            ROOT / "MyWallpaperX/Core/SteamWorkshopScene/Runtime/Session/SceneDesktopWallpaperHost.swift"
        ).read_text(encoding="utf-8")
        self.assertIn("NSApplication.didChangeScreenParametersNotification", client)
        self.assertIn('"cmd": "setDisplayConfiguration"', client)
        self.assertIn("sendDisplayConfiguration()", client)
        self.assertIn("func applyDisplayConfiguration(", host)
        self.assertNotIn("NSApplication.didChangeScreenParametersNotification", host)
        self.assertNotIn("wallpaperRuntimeWillSwitch", host)
        session = (ROOT / "MyWallpaperX/Core/SteamWorkshopScene/Runtime/Session/SceneDesktopWallpaperSession.swift").read_text()
        self.assertIn("NSWorkspace.shared.notificationCenter.addObserver", session)
        self.assertIn("NSWorkspace.shared.notificationCenter.removeObserver", session)

    def test_debug_switch_runner_exercises_same_daemon_and_app_exit(self) -> None:
        runner = (
            ROOT / "MyWallpaperX/App/Debug/Scene/DebugSceneDaemonClientRunner.swift"
        ).read_text(encoding="utf-8")
        self.assertIn("--mwx-debug-scene-switch-root", runner)
        self.assertIn('"switchCompletedInSameDaemon": switchCompleted', runner)
        self.assertIn("uniqueRequests.count >= 2 && uniquePIDs.count == 1", runner)
        switch_exit = runner.split("if switchRootURL != nil {", 1)[1]
        self.assertIn("NSApp.terminate(nil)", switch_exit)

    @unittest.skipUnless(shutil.which("swiftc"), "swiftc is required")
    def test_audio_preserving_switch_keeps_non_audio_controls(self) -> None:
        """Execute the production DEBUG switch-control policy."""
        policy = (
            ROOT
            / "MyWallpaperX/App/Debug/Scene/DebugSceneDaemonSwitchControlPolicy.swift"
        )
        harness = r'''
@main
enum DebugSwitchControlPolicyHarness {
    static func main() {
        var preserved: [String] = []
        DebugSceneDaemonSwitchControlPolicy.exercise(
            preservingAudioCapture: true,
            dispatchPropertyUpdate: { preserved.append("property") },
            dispatchPerformanceProfile: { preserved.append("performance") },
            dispatchAudioLifecycleControls: { preserved.append("audio") }
        )
        precondition(preserved == ["property", "performance"])

        var ordinary: [String] = []
        DebugSceneDaemonSwitchControlPolicy.exercise(
            preservingAudioCapture: false,
            dispatchPropertyUpdate: { ordinary.append("property") },
            dispatchPerformanceProfile: { ordinary.append("performance") },
            dispatchAudioLifecycleControls: { ordinary.append("audio") }
        )
        precondition(ordinary == ["property", "performance", "audio"])
        print("debug-switch-control-policy-ok")
    }
}
'''
        with tempfile.TemporaryDirectory(
            prefix="scene-debug-switch-control-policy-"
        ) as temp:
            temp_path = Path(temp)
            harness_path = temp_path / "Harness.swift"
            executable_path = temp_path / "Harness"
            harness_path.write_text(harness, encoding="utf-8")
            compile_result = subprocess.run(
                [
                    shutil.which("swiftc") or "swiftc",
                    "-D",
                    "DEBUG",
                    str(policy),
                    str(harness_path),
                    "-o",
                    str(executable_path),
                ],
                capture_output=True,
                text=True,
                check=False,
            )
            self.assertEqual(
                compile_result.returncode,
                0,
                compile_result.stdout + compile_result.stderr,
            )
            run_result = subprocess.run(
                [str(executable_path)],
                capture_output=True,
                text=True,
                check=False,
            )
            self.assertEqual(
                run_result.returncode,
                0,
                run_result.stdout + run_result.stderr,
            )
            self.assertEqual(
                run_result.stdout.strip(),
                "debug-switch-control-policy-ok",
            )

    def test_pending_clear_requires_matching_record_identity(self) -> None:
        service = (
            ROOT / "MyWallpaperX/Modules/SteamWorkshop/Core/SteamWorkshopService+Playback.swift"
        ).read_text(encoding="utf-8")
        terminal = service[service.index("func installLaunchPendingObservers") :]
        self.assertIn("clearLaunchPending(matching: recordID)", terminal)
        self.assertNotIn("self.clearLaunchPending()", terminal)
        self.assertNotIn("self?.clearLaunchPending()", terminal)

if __name__ == "__main__":
    unittest.main()

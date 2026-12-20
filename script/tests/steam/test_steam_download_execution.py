"""Real download service methods -> real client -> fake wire -> real descriptor preparation/publication."""
import json
import pathlib
import subprocess
import tempfile
import unittest
from script.tests.steam.test_steam_library_transaction import (
    CORE,
    ROOT,
    SOURCES,
    assert_public_generation_name,
    digest,
)


class SteamDownloadExecutionTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.build = tempfile.TemporaryDirectory(prefix='mwx-steam-execution-build-')
        folder = pathlib.Path(cls.build.name)
        source = (CORE / 'Library/SteamWorkshopService+DownloadLibrarySync.swift').read_text()
        def extract_function(contents, signature):
            start = contents.index(signature)
            opening = contents.index('{', start)
            depth = 0
            for index in range(opening, len(contents)):
                if contents[index] == '{':
                    depth += 1
                elif contents[index] == '}':
                    depth -= 1
                    if depth == 0:
                        return contents[start:index + 1]
            raise AssertionError('unterminated Swift function: ' + signature)
        methods = []
        for name in (
            'publishDownloadedVersion',
            'preparePublishedDownloadRecord',
            'managedDownloadSnapshots',
            'loadManagedDownloadSnapshots',
            'loadLegacyVideoDownloadSnapshot',
        ):
            method = extract_function(source, '    func ' + name + '(')
            if name == 'publishDownloadedVersion':
                boundary = 'let localRecord = latestDownloadRecord(for: request.id).flatMap {'
                if method.count(boundary) != 1:
                    raise AssertionError('expected the one first-download date fallback preparation')
                line = next(line for line in method.splitlines() if boundary in line)
                observation = line[:line.index('let ')] + 'fputs("FIRST DOWNLOAD DATE FALLBACK\\n", stderr)'
                method = method.replace(line, observation + '\n' + line, 1)
            methods.append(method)
        methods.append(extract_function(source, '    nonisolated static func scanLoadDownloadMetadataEntry('))
        methods.append(extract_function(source, '    nonisolated static func scanManagedDownloadSnapshots('))
        methods.append(extract_function(
            source, '    func downloadMetadataFileURL(forVideoURL videoURL:'
        ))
        for signature in ('    private func applyInstalledLibraryRecords(', '    private func finishInstalledLibraryScan('):
            methods.append(extract_function(source, signature).replace('    private func ', '    func ', 1))
        snapshot_type = extract_function(source, 'nonisolated private struct SteamWorkshopInstalledLibrarySnapshot:')
        for signature in ('    private var installedLibrarySnapshotURL:', '    func invalidateInstalledLibrarySnapshot()',
                          '    private func saveInstalledLibrarySnapshot('):
            member = extract_function(source, signature)
            if 'installedLibrarySnapshotURL:' in signature:
                member = member.replace('private var', 'var', 1)
            methods.append(member)
        selection = (CORE / 'Downloads/SteamWorkshopService+DownloadSelection.swift').read_text()
        for signature in (
            '    func deleteSourceFiles(',
            '    private func deleteDownloadIfPossible(',
            '    private func legacyDownloadSnapshot(',
            '    func dismissDownloadInspector(',
        ):
            method = extract_function(selection, signature)
            if signature == '    private func deleteDownloadIfPossible(':
                boundary = 'libraryRoot: library, expectedCommit: expected)'
                if method.count(boundary) != 1:
                    raise AssertionError('expected the system recycle boundary')
                method = method.replace(boundary, '''libraryRoot: library, expectedCommit: expected, recycle: { source in
                        let destination = library.appendingPathComponent(".test-trash", isDirectory: true)
                            .appendingPathComponent(UUID().uuidString + "-" + source.lastPathComponent)
                        try FileManager.default.moveItem(at: source, to: destination)
                        return destination
                    })''')
            methods.append(method.replace('    private func ', '    func ', 1))
        records = (CORE / 'Library/SteamWorkshopService+LibraryRecords.swift').read_text()
        accessors = (CORE / 'Downloads/SteamWorkshopService+DownloadAccessors.swift').read_text()
        methods.append(extract_function(accessors, '    func latestDownloadRecord('))
        methods.append(extract_function(records, '    nonisolated static func localCreationDate('))
        methods.append(extract_function(records, '    nonisolated static func localFileSizeBytes('))
        service = (CORE / 'SteamWorkshopService.swift').read_text()
        methods.append(extract_function(service, '    func upsertInstalledDownloadRecord('))
        metadata = (CORE / 'SteamWorkshopAPIModels.swift').read_text()
        date_resolution = extract_function(metadata, '    func resolvedFirstDownloadDate(')
        publisher = folder / 'Publisher.swift'
        publisher.write_text(
            'import AppKit\nimport Darwin\n' + snapshot_type + '\nextension SteamWorkshopService {\n'
            'func downloadMetadataIndexDirectoryURL() -> URL { '
            'steamDownloadLibraryRootURL.appendingPathComponent('
            '".mywallpaperx-steam-metadata", isDirectory: true) }\n'
            + '\n'.join(methods) + '\n}\nextension SteamWorkshopDownloadMetadataSnapshot {\n' + date_resolution + '\n}'
        )
        # Suspend at the two handoff boundaries without replacing acquisition,
        # descriptor-bound preparation, publication, or cleanup.
        downloads = (CORE / 'Downloads/SteamWorkshopService+Downloads.swift').read_text()
        boundary = '                        try await self.removeOwnedDownloadStaging(cleanupJob)'
        if downloads.count(boundary) != 1:
            raise AssertionError('expected the one original catch cleanup boundary')
        downloads = downloads.replace(boundary,
            '                        await self.stagingCleanupBarrier.wait(for: cleanupJob)\n' + boundary)
        claim = '                try await self.claimLibraryCopy(jobKey: key)'
        if downloads.count(claim) != 1:
            raise AssertionError('expected one library copy acquisition')
        downloads = downloads.replace(claim, claim + '\n                await self.copyBarrier.wait(for: job)')
        executor = folder / 'Downloads.swift'
        executor.write_text(downloads)
        cls.binary = folder / 'execution'
        subprocess.run(['xcrun', 'swiftc', '-parse-as-library', *map(str, SOURCES),
                        str(ROOT / 'MyWallpaperX/Models/WallpaperReference.swift'),
                        str(ROOT / 'MyWallpaperX/Models/WallpaperSourceImportResult.swift'),
                        str(CORE / 'SteamWorkshopServiceSupport.swift'),
                        str(executor), str(publisher),
                        str(ROOT / 'script/tests/fixtures/steam/SteamReadyUpdateDeletionFixture.swift'),
                        str(ROOT / 'script/tests/fixtures/steam/SteamOpaqueDeletionFixture.swift'),
                        str(ROOT / 'script/tests/fixtures/steam/SteamDownloadLateCleanupFixture.swift'),
                        str(ROOT / 'script/tests/fixtures/steam/SteamDownloadExecutionHarness.swift'), '-o', str(cls.binary)],
                       check=True, timeout=120)

    @classmethod
    def tearDownClass(cls):
        cls.build.cleanup()

    def run_case(self, mode, files=None, staging_siblings=False, expected_type=None):
        with tempfile.TemporaryDirectory(prefix='mwx-steam-execution-', dir='/private/tmp') as directory:
            root = pathlib.Path(directory)
            stage = root / 'staging' / ('job-' + 'a' * 32)
            stage.mkdir(parents=True)
            files = files or {'project.json': b'{"type":"web","file":"index.html"}', 'index.html': b'hello'}
            for name, value in files.items():
                (stage / name).write_bytes(value)
            retained = root / 'staging' / 'older-partial'
            if staging_siblings:
                retained.mkdir()
                (retained / 'sentinel').write_bytes(b'UNRELATED PARTIAL')
                with (retained / 'payload').open('wb') as stream:
                    stream.truncate(17 * 1024 * 1024 * 1024)
            second_stage = root / 'staging' / ('job-' + 'b' * 32)
            if mode.startswith(('late-cleanup-', 'copy-')) or mode in ('concurrent-cancel', 'concurrent-success', 'missing-resume-fresh'):
                second_stage.mkdir(parents=True)
                for name, value in files.items():
                    (second_stage / name).write_bytes(value)
            index = root / 'library' / '.mywallpaperx-steam-metadata'
            index.mkdir(parents=True)
            (index.parent / '.test-trash').mkdir()
            (index / '123456.json').write_text('OLD READY POINTER')
            if mode.startswith('copy-') or mode in ('concurrent-cancel', 'concurrent-success'):
                (index / '654321.json').write_text('OLD SECOND READY POINTER')
            if mode == 'publish-failure':
                index.rename(root / 'outside-index')
                index.symlink_to(root / 'outside-index')
            (root / 'receipt.json').write_text(json.dumps({'data': {
                'receiptVersion': 2, 'contentDigest': digest(files), 'jobId': 'replaced-by-wire-fixture',
                'workshopId': '123456', 'accountSteamId': '76561198000000000', 'stagedComplete': True,
                'manifestId': '123', 'stagingPath': str(stage),
                'stagingDevice': str(stage.stat().st_dev), 'stagingInode': str(stage.stat().st_ino),
                'secondStagingPath': str(second_stage),
                'secondStagingDevice': str(second_stage.stat().st_dev) if second_stage.exists() else None,
                'secondStagingInode': str(second_stage.stat().st_ino) if second_stage.exists() else None,
                'totalBytes': sum(map(len, files.values())), 'verifiedBytes': sum(map(len, files.values()))}}))
            snapshot = root / 'library/cache/installed-records-v1.json'
            snapshot.parent.mkdir(parents=True, exist_ok=True)
            snapshot.write_bytes(b'owned stale display cache')
            result = subprocess.run([str(self.binary), str(root), mode], capture_output=True, text=True, timeout=15)
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertIn('EXECUTION PASS: ' + mode, result.stdout)
            if mode == 'success':
                self.assertFalse(snapshot.exists(), 'real publication invalidates the old display baseline')
            if mode == 'ready-update-delete-startup':
                self.assertEqual(snapshot.read_bytes(), b'owned stale display cache')

            if staging_siblings:
                self.assertEqual((retained / 'payload').stat().st_size, 17 * 1024 * 1024 * 1024)
                self.assertEqual((retained / 'sentinel').read_bytes(), b'UNRELATED PARTIAL')
            if mode == 'success':
                snapshot = json.loads((index / '123456.json').read_text())
                commit = snapshot['commit']
                expected_type = expected_type or json.loads(files['project.json'])['type'].strip().lower()
                type_directory = {'video': 'Video', 'web': 'Web', 'scene': 'Scene', 'unknown': 'Other'}[expected_type]
                self.assertEqual(snapshot['firstDownloadedAt'], commit['committedAt'])
                self.assertEqual(commit['version'], 3)
                self.assertEqual(commit['contentType'], expected_type)
                self.assertEqual(commit['directoryName'], '123456')
                content = root / 'library' / type_directory / commit['directoryName']
                for name, value in files.items():
                    self.assertEqual((content / name).read_bytes(), value)
                self.assertFalse((root / 'library' / '.mywallpaperx-steam-versions').exists())
                incoming = root / 'library' / '.mywallpaperx-steam-incoming'
                self.assertTrue(not incoming.exists() or not any(incoming.iterdir()))
                self.assertFalse(stage.exists())
                self.assertEqual(json.loads((root / 'jobs.json').read_text())['jobs'], [])
            return result

    def test_success_publishes_each_type_and_retires_transients(self):
        fixtures = [
            {'project.json': b'{"type":"video","file":"a.mp4"}', 'a.mp4': b'video'},
            {'project.json': b'{"type":"web","file":"index.html"}', 'index.html': b'web'},
            {'project.json': b'{"type":"scene","file":"scene.json"}', 'scene.pkg': b'scene'},
        ]
        for files in fixtures:
            with self.subTest(project=files['project.json']):
                self.run_case('success', files=files)

    def test_success_preserves_a_download_without_a_project_or_playable_entry(self):
        self.run_case('success', files={'payload.txt': b'preserved'}, expected_type='unknown')

    def test_published_content_becomes_ready_after_an_account_switch_and_scan_invalidation(self):
        self.run_case('published-account-switch')

    def test_success_cleans_a_wide_owned_staging_directory(self):
        files = {f'item-{index}.bin': b'' for index in range(1025)}
        self.run_case('success', files=files, expected_type='unknown')

    def test_existing_staging_siblings_do_not_block_download(self):
        self.run_case('success', staging_siblings=True)

    def test_repeat_download_retains_existing_first_download_date(self):
        for mode in ('preserve-managed-date', 'preserve-id-legacy-date', 'preserve-legacy-video-date',
                     'preserve-legacy-video-cold', 'preserve-local-video-date', 'preserve-local-video-symlink'):
            with self.subTest(mode=mode):
                result = self.run_case(mode)
                preparations = result.stderr.count('FIRST DOWNLOAD DATE FALLBACK\n')
                print(json.dumps({'firstDateFallback': {'mode': mode, 'preparations': preparations}}, sort_keys=True))
                budget = 1 if mode in ('preserve-local-video-date', 'preserve-local-video-symlink') else 0
                self.assertLessEqual(preparations, budget, result.stderr)

    def test_staging_identity_is_persisted_before_helper_acknowledgement(self):
        self.run_case('staging-ack')

    def test_staging_persistence_failure_never_acknowledges_helper_writes(self):
        self.run_case('staging-save-failure')

    def test_invalid_current_jobstore_entry_blocks_helper_start_without_replacement(self):
        self.run_case('corrupt-current-jobstore')

    def test_helper_without_staging_ack_capability_never_starts_download(self):
        self.run_case('missing-staging-ack-capability')

    def test_v1_staging_ack_helper_is_not_half_compatible_with_birth_identity_client(self):
        self.run_case('old-staging-ack-capability')

    def test_old_helper_without_cdn_recovery_never_starts_download(self):
        self.run_case('missing-cdn-capability')

    def test_cdn_denial_reaches_card_and_history_without_publishing_or_allocating(self):
        self.run_case('cdn-forbidden')

    def test_staging_ack_timeout_invalidates_helper_deleted_lease(self):
        self.run_case('staging-ack-timeout')

    def test_allocated_event_rejects_wrong_account_epoch(self):
        self.run_case('allocated-wrong-account-epoch')

    def test_allocated_event_rejects_missing_account_epoch(self):
        self.run_case('allocated-missing-account-epoch')

    def test_allocated_event_rejects_same_device_inode_with_wrong_birth(self):
        self.run_case('allocated-wrong-birth')

    def test_terminal_receipt_cannot_replace_allocated_birth_identity(self):
        self.run_case('terminal-wrong-birth')

    def test_pause_preserves_explicit_request_and_survives_a_failed_cancel_write(self):
        for mode in ('pause-direct', 'pause-queued', 'pause-cancel-write-failure'):
            with self.subTest(mode=mode):
                self.run_case(mode)

    def test_failed_pause_write_keeps_lease_until_explicit_retry_or_cancellation(self):
        for mode in ('unsaved-pause-cancelled', 'unsaved-pause-success', 'unsaved-pause-abandon'):
            with self.subTest(mode=mode):
                self.run_case(mode)

    def test_failed_cancel_write_reports_unsaved_task_and_allows_explicit_retry(self):
        for mode in ('unsaved-cancel-feedback', 'unsaved-cancel-silent'):
            with self.subTest(mode=mode):
                self.run_case(mode)

    def test_cancel_sends_exact_job_and_does_not_publish(self):
        self.run_case('cancel')

    def test_deleting_ready_item_cancels_active_update_before_tombstone(self):
        self.run_case('ready-update-delete')

    def test_delete_preserves_ready_pointer_when_update_cancellation_cannot_persist(self):
        self.run_case('ready-update-delete-save-failure')

    def test_delete_keeps_tombstone_when_cancelled_staging_cleanup_fails(self):
        self.run_case('ready-update-delete-cleanup-failure')

    def test_delete_tombstones_legacy_direct_ready_and_removes_content(self):
        self.run_case('ready-update-delete-legacy')

    def test_delete_removes_the_folder_of_a_legacy_video_project(self):
        self.run_case('ready-update-delete-legacy-project-video')

    def test_delete_keeps_new_workshop_revision_at_same_path(self):
        self.run_case('ready-update-delete-stale-revision')

    def test_delete_keeps_replacement_legacy_video_at_a_different_path(self):
        self.run_case('ready-update-delete-legacy-video-stale-path')

    def test_delete_does_not_cancel_matching_id_after_ready_record_is_replaced(self):
        self.run_case('ready-update-delete-managed-now-failed')

    def test_delete_finds_legacy_video_metadata_by_exported_basename(self):
        self.run_case('ready-update-delete-legacy-video')

    def test_numeric_legacy_video_alias_does_not_block_managed_index(self):
        self.run_case('ready-update-delete-legacy-video-numeric-alias')

    def test_commit_bearing_legacy_video_alias_fails_before_cancellation_or_tombstone(self):
        self.run_case('ready-update-delete-legacy-video-commit-bearing-alias')

    def test_delete_publish_failure_keeps_legacy_video_pointer_and_content(self):
        self.run_case('ready-update-delete-legacy-video-publish-failure')

    def test_delete_fails_closed_when_ready_metadata_is_corrupt(self):
        self.run_case('ready-update-delete-metadata-failure')

    def test_switch_rejects_old_result(self):
        self.run_case('switch')

    def test_publication_failure_preserves_old_pointer(self):
        self.run_case('publish-failure')

    def test_busy_retry_reuses_queued_identity_and_staging(self):
        self.run_case('busy-retry')

    def test_abandon_removes_failed_intent_and_only_owned_staging(self):
        self.run_case('abandon')

    def test_network_failure_persists_and_explicit_retry_reuses_job(self):
        self.run_case('network-failure')

    def test_missing_persisted_resume_lease_restarts_fresh_on_same_retry(self):
        self.run_case('missing-resume-fresh')

    def test_manifest_mismatch_invalidates_and_cleans_recovery_identity(self):
        self.run_case('manifest-mismatch')

    def test_first_progress_rejects_same_name_replacement_before_binding(self):
        self.run_case('prebind-replacement')

    def test_cancel_one_of_two_active_jobs_does_not_retire_the_other(self):
        self.run_case('concurrent-cancel')

    def test_disk_full_retains_recoverable_staging_and_surfaces_action(self):
        self.run_case('disk-full')

    def test_two_successes_serialize_library_copy_and_publish_both(self):
        self.run_case('concurrent-success')

    def test_staged_copy_handoff_keeps_one_owner_and_rechecks_waiting_jobs(self):
        for mode in ('copy-handoff', 'copy-owner-cancel', 'copy-owner-error', 'copy-waiter-cancel', 'copy-epoch'):
            with self.subTest(mode=mode):
                self.run_case(mode)

    def test_old_published_metadata_is_not_imported_or_rewritten(self):
        self.run_case('current-only-metadata')

    def test_pause_and_cancel_are_scoped_to_the_original_transfer(self):
        for mode in ('late-cleanup-pause-drain', 'late-cleanup-pause-cancel',
                     'late-cleanup-pause-integrity', 'late-cleanup-cancel-pause'):
            with self.subTest(mode=mode):
                self.run_case(mode)

    def test_pause_after_helper_rejection_cannot_requeue_invalid_staging(self):
        for code in ('integrity', 'unsupportedContent', 'protocolMismatch'):
            with self.subTest(code=code):
                self.run_case('late-cleanup-decided-' + code)

    def test_late_cleanup_cannot_project_into_new_request_or_new_attempt(self):
        for mode in ('late-cleanup-new-job', 'late-cleanup-new-attempt', 'late-cleanup-new-account'):
            with self.subTest(mode=mode):
                self.run_case(mode)

    def test_startup_warm_record_cannot_delete_before_fresh_source_load(self):
        self.run_case('ready-update-delete-startup')

    def test_delete_local_only_content_without_index(self):
        self.run_case('ready-update-delete-local-only')

    def test_delete_refuses_stale_location_without_unpublishing_current_source(self):
        self.run_case('ready-update-delete-stale-location')

    def test_delete_scene_waits_for_consumer_release(self):
        self.run_case('ready-update-delete-scene')

    def test_delete_and_late_source_reload_do_not_close_another_current_inspector(self):
        self.run_case('ready-update-delete-inspector-other')

    def test_delete_retires_current_detail_request_and_cache_after_file_success(self):
        self.run_case('ready-update-delete-inspector-current')

    def test_busy_scene_removal_preserves_ready_pointer_and_content(self):
        self.run_case('ready-update-delete-scene-busy')

    def test_opaque_source_ids_delete_only_the_exact_file_and_keep_partial_results(self):
        self.run_case('opaque-source-delete')


if __name__ == '__main__':
    unittest.main()

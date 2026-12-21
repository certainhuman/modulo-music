"""Tests of clean_build_cache.py, on made-up checkouts of their own.

    python -m unittest discover -s tool
"""

import os
import shutil
import subprocess
import sys
import tempfile
import time
import unittest
from pathlib import Path
from unittest import mock

sys.dont_write_bytecode = True
sys.path.insert(0, str(Path(__file__).resolve().parent))

import clean_build_cache as cleanup  # noqa: E402

OLD = 'a' * 16
USED = 'b' * 16
NEW = 'c' * 16


class CleanBuildCache(unittest.TestCase):
    def setUp(self):
        made = tempfile.mkdtemp(prefix='modulo-cleanup-')
        self.addCleanup(shutil.rmtree, made, True)
        # As git gives it: without Windows' short names.
        self.folder = Path(made).resolve()
        self.repo = self.folder / 'repo'
        self.repo.mkdir()
        self.git('init', '-q')
        (self.repo / '.gitignore').write_text('/target/\n/data/\n/app/build/\n.dart_tool/\n')
        self.git('add', '.gitignore')
        self.git('commit', '-q', '-m', 'start')
        self.long_ago = time.time() - 40 * cleanup.DAY
        self.lines = []

    def git(self, *args):
        subprocess.run(
            [
                'git', '-c', 'user.name=Test', '-c', 'user.email=test@example.invalid',
                '-c', 'commit.gpgsign=false', '-c', f'core.hooksPath={self.folder / "no-hooks"}',
                '-C', str(self.repo), *args,
            ],
            check=True,
            capture_output=True,
        )

    def file(self, name, text='x' * 100, base=None):
        path = (base or self.repo) / name
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(text)
        return path

    def age(self, base=None):
        base = base or self.folder
        for top, folders, files in os.walk(base):
            if '.git' in folders:
                folders.remove('.git')
            for name in folders + files:
                os.utime(Path(top) / name, (self.long_ago, self.long_ago))

    def profile(self, where='target/debug', base=None):
        for name in cleanup.LOCKS:
            self.file(f'{where}/{name}', '', base)
        self.file(f'{where}/.fingerprint/keep', '', base)
        return (base or self.repo) / where

    def unit(self, key, where='target/debug', crate='some-crate', base=None):
        name = crate.replace('-', '_')
        return [
            self.file(f'{where}/.fingerprint/{crate}-{key}/lib-{name}', base=base),
            self.file(f'{where}/deps/lib{name}-{key}.rlib', base=base),
            self.file(f'{where}/deps/{name}-{key}.pdb', base=base),
            self.file(f'{where}/deps/{name}-{key}.{name}.1-cgu.0.rcgu.o', base=base),
            self.file(f'{where}/build/{crate}-{key}/out/generated.rs', base=base),
        ]

    def clean(self, delete=True, days=14):
        return cleanup.clean(self.repo, days, delete, self.lines.append)

    def said(self, words):
        return any(words in line for line in self.lines)

    def test_without_delete_nothing_goes(self):
        self.profile()
        made = self.unit(OLD)
        self.age()
        self.assertTrue(self.clean(delete=False))
        self.assertTrue(all(path.exists() for path in made))
        self.assertTrue(self.said('--delete'), self.lines)

    def test_old_units_go_and_new_ones_stay(self):
        self.profile()
        old = self.unit(OLD)
        self.age()
        new = self.unit(NEW)
        self.assertTrue(self.clean())
        self.assertFalse(any(path.exists() for path in old))
        self.assertTrue(all(path.exists() for path in new))

    def test_built_long_ago_but_read_lately_stays(self):
        self.profile()
        made = self.unit(USED)
        self.age()
        made[0].read_bytes()
        self.clean()
        self.assertTrue(all(path.exists() for path in made))

    def test_a_leftover_without_a_fingerprint_goes_by_its_own_age(self):
        self.profile()
        old = self.file(f'target/debug/deps/leftover-{OLD}.exe')
        self.age()
        new = self.file(f'target/debug/deps/leftover-{NEW}.exe')
        self.clean()
        self.assertFalse(old.exists())
        self.assertTrue(new.exists())

    def test_newer_cargos_folders_per_unit(self):
        where = 'target/release'
        for name in cleanup.LOCKS:
            self.file(f'{where}/{name}', '')
        made = {}
        for key in (OLD, USED):
            made[key] = self.file(f'{where}/build/some-crate/{key}/fingerprint/lib-some_crate')
            self.file(f'{where}/build/some-crate/{key}/out/libsome_crate.rlib')
        self.age()
        made[USED].read_bytes()
        self.clean()
        self.assertFalse(made[OLD].parent.parent.exists())
        self.assertTrue(made[USED].exists())

    def test_old_incremental_state_goes(self):
        self.profile()
        old = self.file('target/debug/incremental/some_crate-0aw0zbfgbhsmn/s-1/query-cache.bin')
        self.age()
        new = self.file('target/debug/incremental/some_crate-319qc2r977nd7/s-2/query-cache.bin')
        self.clean()
        self.assertFalse(old.exists())
        self.assertTrue(new.exists())

    def test_what_was_built_to_be_run_and_data_stay(self):
        self.profile()
        kept = [
            self.file(name)
            for name in (
                'target/debug/modulo-server.exe',
                'target/debug/modulo_server.pdb',
                'target/debug/deps/modulo_bridge.dll',
                'target/.rustc_info.json',
                'app/build/windows/x64/runner/Release/modulo.exe',
                'app/build/web/main.dart.js',
                f'app/build/web/asset-{OLD}.png',
                'app/.dart_tool/package_config.json',
                'app/.dart_tool/flutter_build/dart_plugin_registrant.dart',
                f'data/backup-{OLD}.db',
                'data/modulo.db',
                'app/data/modulo.db',
            )
        ]
        self.age()
        self.clean()
        for path in kept:
            self.assertTrue(path.exists(), path)

    def test_flutters_old_state_goes(self):
        old = [
            self.file(f'app/.dart_tool/flutter_build/{"1" * 32}/app.dill'),
            self.file(f'app/build/{"3" * 32}.cache.dill.track.dill'),
            self.file(f'app/build/test_cache/build/{"5" * 32}.cache.dill.track.dill'),
        ]
        self.age()
        # As Flutter reads the state of the build before the one it makes.
        old[0].read_bytes()
        new = [
            self.file(f'app/.dart_tool/flutter_build/{"2" * 32}/app.dill'),
            self.file(f'app/build/{"4" * 32}.cache.dill.track.dill'),
            self.file(f'app/build/test_cache/build/{"6" * 32}.cache.dill.track.dill'),
        ]
        self.clean()
        self.assertFalse(any(path.exists() for path in old))
        self.assertTrue(all(path.exists() for path in new))

    def test_cargokits_folders_inside_the_apps_build(self):
        where = 'app/build/windows/x64/plugins/rust_builder/cargokit_build/bridge/release'
        self.profile(where)
        old = self.unit(OLD, where)
        self.age()
        self.clean()
        self.assertFalse(any(path.exists() for path in old))

    def test_the_apps_bridge(self):
        where = 'app/.dart_tool/bridge/x86_64-pc-windows-msvc/release'
        self.profile(where)
        old = self.unit(OLD, where)
        used = self.unit(USED, where)
        self.age()
        used[0].read_bytes()
        self.clean()
        self.assertFalse(any(path.exists() for path in old))
        self.assertTrue(all(path.exists() for path in used))

    def test_other_worktrees_are_cleaned_too(self):
        other = self.folder / 'other'
        self.git('worktree', 'add', '-q', '--detach', str(other))
        self.profile(base=other)
        old = self.unit(OLD, base=other)
        self.age()
        self.clean()
        self.assertFalse(any(path.exists() for path in old))

    def test_a_folder_git_does_not_ignore_is_left(self):
        (self.repo / '.gitignore').write_text('/data/\n')
        self.profile()
        made = self.unit(OLD)
        self.age()
        self.clean()
        self.assertTrue(all(path.exists() for path in made))

    def test_a_profile_being_built_in_is_skipped(self):
        profile = self.profile()
        made = self.unit(OLD)
        self.age()
        held = os.open(profile / '.cargo-lock', os.O_RDWR)
        try:
            cleanup.lock(held)
            self.clean()
            cleanup.unlock(held)
        finally:
            os.close(held)
        self.assertTrue(all(path.exists() for path in made))
        self.assertTrue(self.said('a build is using it'), self.lines)

    def test_where_last_access_is_not_kept_nothing_goes(self):
        self.profile()
        made = self.unit(OLD)
        self.age()
        with mock.patch.object(cleanup, 'keeps_last_access', return_value=False):
            self.assertFalse(self.clean())
        self.assertTrue(all(path.exists() for path in made))

    def test_what_vanishes_while_it_is_looked_at_is_not_old(self):
        self.profile()
        made = self.unit(OLD)
        self.age()
        real = cleanup.files_under

        def vanishing(path):
            if '.fingerprint' in path.parts:
                raise FileNotFoundError(2, 'gone', str(path))
            yield from real(path)

        with mock.patch.object(cleanup, 'files_under', side_effect=vanishing):
            self.assertTrue(self.clean())
        self.assertTrue(all(path.exists() for path in made))

    def test_what_cannot_be_deleted_keeps_its_fingerprint(self):
        self.profile()
        made = self.unit(OLD)
        self.age()
        real = cleanup.remove

        def in_use(path):
            if path.suffix == '.pdb':
                raise PermissionError(13, 'in use', str(path))
            real(path)

        with mock.patch.object(cleanup, 'remove', side_effect=in_use):
            self.assertFalse(self.clean())
        self.assertTrue(made[0].exists())

    def test_room_freed_leaves_out_files_linked_from_elsewhere(self):
        self.profile()
        linked = self.file(f'target/debug/deps/libone-{OLD}.rlib', 'x' * 5000)
        os.link(linked, self.repo / 'target/debug/libone.rlib')
        alone = self.file(f'target/debug/deps/libtwo-{OLD}.rlib', 'x' * 700)
        self.assertEqual(cleanup.size_of([cleanup.Old([linked, alone])]), 700)

    def link(self, link, to):
        link.parent.mkdir(parents=True, exist_ok=True)
        if os.name == 'nt':
            subprocess.run(['cmd', '/c', 'mklink', '/J', str(link), str(to)], check=True, capture_output=True)
        else:
            link.symlink_to(to, target_is_directory=True)

    def unlink(self, link):
        if os.path.lexists(link):
            cleanup.remove(link)

    def test_links_are_never_followed(self):
        outside = self.folder / 'outside'
        self.profile('debug', base=outside)
        precious = self.unit(OLD, 'debug', base=outside)
        self.profile()
        old = self.file(f'target/debug/build/linking-{OLD}/out/file')
        self.age()
        links = [
            self.repo / 'target/elsewhere',
            old.parent / 'link',
            self.repo / 'app/build',
        ]
        for link in links:
            self.link(link, outside)
            self.addCleanup(self.unlink, link)
        for changed in (old.parent.parent, old.parent):
            os.utime(changed, (self.long_ago, self.long_ago))
        self.clean()
        self.assertTrue(all(path.exists() for path in precious))
        self.assertFalse(old.exists())


if __name__ == '__main__':
    unittest.main()

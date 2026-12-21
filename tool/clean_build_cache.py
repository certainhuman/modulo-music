"""Deletes build cache that no build has used for a while.

    python tool/clean_build_cache.py             says what it would delete
    python tool/clean_build_cache.py --delete    deletes it
    python tool/clean_build_cache.py --days 30   counts as old after 30 days, not 14

It looks in this checkout and its other git worktrees, and only in their
`target/`, `app/build/`, `app/.dart_tool/bridge/` and
`app/.dart_tool/flutter_build/`, where git ignores them and they are not links
to somewhere else. There it deletes only what is rebuilt when missing:

- Cargo's units (a crate built one way, under a hash of its own), also those
  of the app's bridge, in `app/.dart_tool/bridge/`, and those Cargokit, which
  built it before, left in `app/build/`;
- Cargo's incremental state;
- Flutter's state of each way the app was built or tested.

What was built to be run stays: the programs, the apps, the web app.

When a unit was written says nothing about its use: a dependency built a month
ago serves every build since. A build reads the fingerprint of each unit it
uses, so the file system's time of last access says it. Where that is not
kept, nothing is deleted. Flutter is the other way round: it reads the state
of the build before as well, and writes in that of the one it is making, so
its states go by when they were written.
"""

import argparse
import os
import re
import stat
import subprocess
import sys
import tempfile
import time
from pathlib import Path

DAY = 24 * 60 * 60
DEFAULT_DAYS = 14
# Linux moves a file's time of last access only once a day.
FEWEST_DAYS = 2

LOCKS = ('.cargo-lock', '.cargo-build-lock', '.cargo-artifact-lock')
HASH = re.compile(r'[0-9a-f]{16}')
HASH_IN_NAME = re.compile(r'-([0-9a-f]{16})(?=\.|$)')
FLUTTER_STATE = re.compile(r'[0-9a-f]{32}')
FLUTTER_TEST_STATE = re.compile(r'[0-9a-f]{32}\.cache\.dill\.track\.dill')
# Where in app/build Flutter keeps that: for tests on this machine, and in a browser.
FLUTTER_TEST_PLACES = (('test_cache', 'build'), ())


def is_link(path):
    """Whether it leads elsewhere: a symbolic link, or a junction on Windows."""
    info = os.lstat(path)
    return stat.S_ISLNK(info.st_mode) or bool(
        getattr(info, 'st_file_attributes', 0) & getattr(stat, 'FILE_ATTRIBUTE_REPARSE_POINT', 0)
    )


def children(folder):
    """What is in a folder, leaving out links."""
    if not Path(folder).is_dir():
        return []
    return [path for path in sorted(Path(folder).iterdir()) if not is_link(path)]


def files_under(path):
    if path.is_dir():
        for child in children(path):
            yield from files_under(child)
    elif path.is_file():
        yield path


def last_used(paths, reading=True):
    """When any file under paths was last written or, if reading counts, read."""
    latest = 0
    try:
        for path in paths:
            # A folder's own time of last access moves when it is merely listed.
            if path.is_dir():
                latest = max(latest, os.stat(path).st_mtime)
            for file in files_under(path):
                # Asked of each file: a folder's listing can have an older time.
                info = os.stat(file)
                latest = max(latest, info.st_atime, info.st_mtime) if reading else max(latest, info.st_mtime)
    except OSError:
        # Changing under us, or not to be read: not known to be old.
        return float('inf')
    # Nothing there to go by is not known to be old either.
    return latest or float('inf')


class Old:
    """Something old: deleted in order, each part only if those before went."""

    def __init__(self, parts):
        self.parts = parts

    def delete(self):
        for part in self.parts:
            remove(part)


def remove(path):
    if is_link(path):
        # The link, and never what it leads to.
        try:
            os.unlink(path)
        except OSError:
            os.rmdir(path)
    elif path.is_dir():
        for child in path.iterdir():
            remove(child)
        path.rmdir()
    else:
        path.unlink()


def old_in_profile(profile, before):
    """What is old in one of Cargo's profile folders, such as target/debug."""
    fingerprints = {}
    built = {}
    units = []
    for entry in children(profile / '.fingerprint'):
        if found := HASH_IN_NAME.search(entry.name):
            fingerprints.setdefault(found.group(1), []).append(entry)
    for place in ('deps', 'examples', 'build'):
        for entry in children(profile / place):
            if found := HASH_IN_NAME.search(entry.name):
                built.setdefault(found.group(1), []).append(entry)
            elif place == 'build' and entry.is_dir():
                # Newer Cargo gives each unit a folder: build/<package>/<hash>.
                for unit in children(entry):
                    if HASH.fullmatch(unit.name) and unit.is_dir():
                        units.append(unit)

    old = []
    for key in sorted(fingerprints.keys() | built.keys()):
        marks = fingerprints.get(key, [])
        made = built.get(key, [])
        if last_used(marks or made) < before:
            # The fingerprint last: while it is there, so is what it is of, or
            # Cargo sees what is missing and builds it again.
            old.append(Old(made + marks))
    for unit in units:
        mark = unit / 'fingerprint'
        if last_used([mark if mark.is_dir() else unit]) < before:
            old.append(Old([unit]))
    for state in children(profile / 'incremental'):
        if last_used([state]) < before:
            old.append(Old([state]))
    return old


def profiles_under(folder):
    """Cargo's profile folders anywhere under a folder."""
    try:
        inside = children(folder)
    except OSError:
        # Not to be read, so nothing of it is deleted.
        return
    for child in inside:
        if not child.is_dir():
            continue
        if any((child / name).is_file() for name in LOCKS) and (
            (child / '.fingerprint').is_dir() or (child / 'build').is_dir()
        ):
            yield child
        else:
            yield from profiles_under(child)


class Busy(Exception):
    """A build is using the folder."""


class CargoLocks:
    """Holds a profile's locks, so that Cargo waits rather than builds in it."""

    def __init__(self, profile):
        self.paths = [profile / name for name in LOCKS if (profile / name).is_file()]
        self.held = []

    def __enter__(self):
        try:
            for path in self.paths:
                file = os.open(path, os.O_RDWR)
                try:
                    lock(file)
                except OSError:
                    os.close(file)
                    raise
                self.held.append(file)
        except OSError:
            self.__exit__()
            raise Busy from None
        return self

    def __exit__(self, *_):
        while self.held:
            file = self.held.pop()
            unlock(file)
            os.close(file)


if os.name == 'nt':
    import msvcrt

    def lock(file):
        os.lseek(file, 0, os.SEEK_SET)
        msvcrt.locking(file, msvcrt.LK_NBLCK, 1)

    def unlock(file):
        os.lseek(file, 0, os.SEEK_SET)
        msvcrt.locking(file, msvcrt.LK_UNLCK, 1)
else:
    import fcntl

    def lock(file):
        fcntl.flock(file, fcntl.LOCK_EX | fcntl.LOCK_NB)

    def unlock(file):
        fcntl.flock(file, fcntl.LOCK_UN)


def git(checkout, *args):
    return subprocess.run(['git', '-C', str(checkout), *args], capture_output=True, encoding='utf-8')


def checkouts(repo):
    """Every worktree of the repository that is still there."""
    listed = git(repo, 'worktree', 'list', '--porcelain')
    if listed.returncode:
        sys.exit(f'{repo} is not a git checkout: nothing was deleted.')
    paths = [Path(line.removeprefix('worktree ')) for line in listed.stdout.splitlines() if line.startswith('worktree ')]
    return [path for path in paths if path.is_dir()]


def cache_folder(checkout, name):
    """The folder, if it is really there in the checkout and git ignores it."""
    folder = checkout / name
    if not folder.is_dir():
        return None
    expected = os.path.join(os.path.realpath(checkout), *name.split('/'))
    if os.path.normcase(os.path.realpath(folder)) != os.path.normcase(expected):
        return None
    if git(checkout, 'check-ignore', '-q', f'{name}/').returncode:
        return None
    return folder


def keeps_last_access(folder):
    """Whether reading a file there moves its time of last access."""
    handle, name = tempfile.mkstemp(prefix='.last-access-', dir=folder)
    try:
        os.write(handle, b'read me')
        os.close(handle)
        long_ago = time.time() - 30 * DAY
        os.utime(name, (long_ago, long_ago))
        with open(name, 'rb') as file:
            file.read()
        return os.stat(name).st_atime > long_ago + DAY
    finally:
        os.unlink(name)


def size_of(olds):
    """The room deleting them frees: a file linked from elsewhere frees none."""
    seen = {}
    total = 0
    for old in olds:
        try:
            for part in old.parts:
                for file in files_under(part):
                    info = os.stat(file)
                    key = (info.st_dev, info.st_ino)
                    seen[key] = seen.get(key, 0) + 1
                    if seen[key] == info.st_nlink:
                        total += info.st_size
        except OSError:
            continue
    return total


def human(size):
    for unit in ('bytes', 'KB', 'MB', 'GB'):
        if size < 1000 or unit == 'GB':
            return f'{size:.0f} {unit}' if unit in ('bytes', 'KB') else f'{size:.1f} {unit}'
        size /= 1000


def clean(repo, days, delete, say=print):
    """Deletes what is old, or says what it would. Returns whether all of it could be."""
    trees = checkouts(repo)
    places = []
    for checkout in trees:
        for name in ('target', 'app/build', 'app/.dart_tool/bridge', 'app/.dart_tool/flutter_build'):
            if folder := cache_folder(checkout, name):
                places.append((name, folder))
    if not places:
        say('There is no build cache.')
        return True
    if not all(keeps_last_access(folder) for _, folder in places):
        say(
            'This disk does not record when files are last read, so old cache cannot be told '
            'from cache in use. Nothing was deleted; `cargo clean` and `flutter clean` delete all of it.'
        )
        return False

    before = time.time() - days * DAY
    main = trees[0]
    total = 0
    complete = True

    def settle(place, olds):
        nonlocal total, complete
        if not olds:
            return
        going = olds
        # Reckoned first: there is nothing to measure afterwards.
        size = size_of(olds)
        if delete:
            going = []
            kept = []
            for old in olds:
                try:
                    old.delete()
                    going.append(old)
                except OSError as error:
                    kept.append(old)
                    complete = False
                    say(f'  left, in use or not to be deleted: {error.filename or place}')
            if kept:
                size = max(0, size - size_of(kept))
        total += size
        say(f'  {os.path.relpath(place, main)}: {len(going)} old, {human(size)}')

    def not_read(place, error):
        nonlocal complete
        complete = False
        say(f'  {os.path.relpath(place, main)}: left, as it could not be read ({error.strerror})')

    say(f'{"Deleting" if delete else "Would delete"} what no build has used for {days} days:')
    for name, folder in places:
        try:
            if name == 'app/.dart_tool/flutter_build':
                states = [path for path in children(folder) if path.is_dir() and FLUTTER_STATE.fullmatch(path.name)]
                settle(folder, [Old([path]) for path in states if last_used([path], reading=False) < before])
                continue
            for profile in profiles_under(folder):
                try:
                    with CargoLocks(profile):
                        settle(profile, old_in_profile(profile, before))
                except Busy:
                    say(f'  {os.path.relpath(profile, main)}: skipped, as a build is using it')
                except OSError as error:
                    not_read(profile, error)
            if name == 'app/build':
                for parts in FLUTTER_TEST_PLACES:
                    place = folder
                    for part in parts:
                        place /= part
                        if not place.is_dir() or is_link(place):
                            break
                    else:
                        states = [path for path in children(place) if FLUTTER_TEST_STATE.fullmatch(path.name)]
                        settle(place, [Old([path]) for path in states if last_used([path]) < before])
        except OSError as error:
            not_read(folder, error)

    if delete:
        say(f'Freed {human(total)}.')
    elif total:
        say(f'That is {human(total)}. Run it again with --delete to delete it.')
    else:
        say('Nothing is that old.')
    return complete


def days_of(text):
    days = int(text)
    if days < FEWEST_DAYS:
        raise argparse.ArgumentTypeError(f'at least {FEWEST_DAYS}')
    return days


def main():
    options = argparse.ArgumentParser(description='Deletes build cache that no build has used for a while.')
    options.add_argument('--delete', action='store_true', help='delete it, rather than only say what would be')
    options.add_argument(
        '--days', type=days_of, default=DEFAULT_DAYS, help=f'how long unused counts as old ({DEFAULT_DAYS})'
    )
    given = options.parse_args()
    return 0 if clean(Path(__file__).resolve().parent.parent, given.days, given.delete) else 1


if __name__ == '__main__':
    sys.exit(main())

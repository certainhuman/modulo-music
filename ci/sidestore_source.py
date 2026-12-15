#!/usr/bin/env python3
"""Writes the SideStore source for a release: the JSON that SideStore (and
AltStore) read to install the iOS app and to find its updates, in AltStore's
source format (https://faq.altstore.io/developers/make-a-source).

The release workflow runs it with the release's .ipa, and with the source
published with the release before, whose versions are kept after the new
one, newest first, as SideStore expects. Everything about the app that must
match the .ipa (bundle ID, version, build, minimum iOS, the permissions it
asks for) is read from the .ipa's Info.plist, so it cannot drift from it.

    python3 ci/sidestore_source.py --ipa Modulo-0.15.0-ios.ipa \\
        --download-url https://.../Modulo-0.15.0-ios.ipa \\
        --icon-url https://.../app_icon_1024.png \\
        --release-url https://.../releases/tag/v0.15.0 \\
        --source-url https://.../releases/latest/download/sidestore.json \\
        [--previous old-sidestore.json] [--date 2026-12-15] \\
        --output sidestore.json
"""
import argparse
import datetime
import json
import plistlib
import re
import sys
import zipfile
from pathlib import Path

# Versions kept in the source, newest first. Each points at an .ipa of its
# own release, which stays where it is.
KEEP = 20

DESCRIPTION = (
    'Modulo plays the music on your own Modulo server: your library, '
    'playlists and radio, streamed or downloaded to listen to offline. '
    'You need a Modulo server to sign in to.'
)


def info_plist(ipa):
    """The app's Info.plist, from Payload/<name>.app/Info.plist."""
    with zipfile.ZipFile(ipa) as archive:
        names = [name for name in archive.namelist()
                 if re.fullmatch(r'Payload/[^/]+\.app/Info\.plist', name)]
        if len(names) != 1:
            sys.exit(f'{ipa}: expected one Payload/*.app/Info.plist, '
                     f'found {names}')
        return plistlib.loads(archive.read(names[0]))


def main():
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument('--ipa', required=True, type=Path)
    parser.add_argument('--download-url', required=True)
    parser.add_argument('--icon-url', required=True)
    parser.add_argument('--release-url', required=True)
    parser.add_argument('--source-url', required=True)
    parser.add_argument('--website', default='')
    parser.add_argument('--previous', type=Path)
    parser.add_argument('--date', default=datetime.datetime.now(
        datetime.timezone.utc).date().isoformat())
    parser.add_argument('--output', required=True, type=Path)
    args = parser.parse_args()

    info = info_plist(args.ipa)
    bundle_id = info['CFBundleIdentifier']
    version = info['CFBundleShortVersionString']
    build = info['CFBundleVersion']
    size = args.ipa.stat().st_size
    # SideStore refuses an app that asks for more than its source says.
    # Unsigned, the .ipa carries no entitlements; SideStore adds the ones
    # its signing needs. Its privacy permissions are the usage descriptions.
    privacy = {key: value for key, value in sorted(info.items())
               if key.endswith('UsageDescription')}

    release = {
        'version': version,
        'buildVersion': build,
        'marketingVersion': version,
        'date': args.date,
        'localizedDescription': f'Modulo {version}. What changed: '
                                f'{args.release_url}',
        'downloadURL': args.download_url,
        'size': size,
        'minOSVersion': info.get('MinimumOSVersion', '15.0'),
    }

    versions = [release]
    if args.previous is not None and args.previous.is_file():
        with open(args.previous, encoding='utf-8') as f:
            previous = json.load(f)
        for app in previous.get('apps', []):
            if app.get('bundleIdentifier') != bundle_id:
                continue
            for old in app.get('versions', []):
                if (old.get('version'), old.get('buildVersion')) != (
                        version, build):
                    versions.append(old)
    versions = versions[:KEEP]

    app = {
        'name': 'Modulo',
        'bundleIdentifier': bundle_id,
        'developerName': 'Modulo',
        'subtitle': 'Your music, from your own server.',
        'localizedDescription': DESCRIPTION,
        'iconURL': args.icon_url,
        'category': 'entertainment',
        'versions': versions,
        'appPermissions': {'entitlements': [], 'privacy': privacy},
        # The same newest version again, as AltStore's sources had it before
        # `versions`, for older SideStore releases that still read these.
        'version': version,
        'versionDate': args.date,
        'versionDescription': release['localizedDescription'],
        'downloadURL': args.download_url,
        'size': size,
        'screenshotURLs': [],
    }
    source = {
        'name': 'Modulo',
        # Older SideStore releases need an identifier; newer ones go by the
        # source's address.
        'identifier': f'{bundle_id}.source',
        'sourceURL': args.source_url,
        'subtitle': 'The Modulo music app, for SideStore.',
        'description': DESCRIPTION,
        'iconURL': args.icon_url,
        'featuredApps': [bundle_id],
        'apps': [app],
        'news': [],
    }
    if args.website:
        source['website'] = args.website

    args.output.parent.mkdir(parents=True, exist_ok=True)
    with open(args.output, 'w', encoding='utf-8', newline='\n') as f:
        json.dump(source, f, indent=2, ensure_ascii=False)
        f.write('\n')
    print(f'{args.output}: {bundle_id} {version} ({build}), {size} bytes, '
          f'{len(versions)} version(s)')


if __name__ == '__main__':
    main()

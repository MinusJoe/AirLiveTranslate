#!/usr/bin/env python3
"""Validate a real iPhone archive and package it for the owner's separate signing step."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import plistlib
import shutil
import stat
import struct
from urllib.parse import quote, urlsplit
import zipfile


def validate_app(app):
    with (app / 'Info.plist').open('rb') as stream:
        info = plistlib.load(stream)
    if info.get('DTPlatformName') != 'iphoneos' or info.get('CFBundleSupportedPlatforms') != ['iPhoneOS']:
        raise ValueError('Refusing to package a simulator or unknown-platform application as an iPhone IPA')
    executable_name = info.get('CFBundleExecutable', '')
    if not executable_name or Path(executable_name).name != executable_name:
        raise ValueError('Invalid bundle executable name')
    binary = (app / executable_name).read_bytes()
    if len(binary) < 32:
        raise ValueError('Missing Mach-O header')
    magic, cpu, _, filetype, commands, command_bytes, _, _ = struct.unpack_from('<8I', binary)
    if magic != 0xFEEDFACF or cpu != 0x0100000C or filetype != 2:
        raise ValueError('Expected an arm64 iPhone Mach-O executable')
    if 32 + command_bytes > len(binary):
        raise ValueError('Truncated Mach-O load commands')
    platforms = []
    cursor = 32
    for _ in range(commands):
        if cursor + 8 > 32 + command_bytes:
            raise ValueError('Invalid load-command boundary')
        command, size = struct.unpack_from('<II', binary, cursor)
        if size < 8 or cursor + size > 32 + command_bytes:
            raise ValueError('Invalid Mach-O load-command size')
        if command == 0x32:
            if size < 24:
                raise ValueError('Invalid LC_BUILD_VERSION command')
            platforms.append(struct.unpack_from('<I', binary, cursor + 8)[0])
        cursor += size
    if cursor != 32 + command_bytes or platforms != [2]:
        raise ValueError('Executable is not built for the iOS device platform')
    if (app / 'embedded.mobileprovision').exists() or (app / '_CodeSignature').exists():
        raise ValueError('Expected an unsigned archive without a distribution profile/resource seal')
    return info


DEFAULT_DOWNLOAD_BASE = 'https://github.com/MinusJoe/AirLiveTranslate/releases/download'


def release_asset_url(base, tag, filename):
    parts = urlsplit(base)
    if parts.scheme != 'https' or not parts.hostname or parts.username is not None or parts.password is not None or parts.query or parts.fragment:
        raise ValueError('The update download base must be an HTTPS URL without credentials, query or fragment')
    return f"{base.rstrip('/')}/{quote(tag, safe='')}/{quote(filename, safe='')}"


def add_directory(archive, name):
    entry = zipfile.ZipInfo(name.rstrip('/') + '/')
    entry.create_system = 3
    entry.external_attr = ((stat.S_IFDIR | 0o755) << 16) | 0x10
    archive.writestr(entry, b'')


def package(app, destination, download_base=DEFAULT_DOWNLOAD_BASE):
    app = app.resolve(strict=True)
    if not app.is_dir() or app.suffix != '.app':
        raise ValueError('Input must be an archived .app directory')
    info = validate_app(app)
    widget = app / 'PlugIns' / 'AirLiveControls.appex'
    if not widget.is_dir():
        raise ValueError('Missing embedded Control Center extension')
    widget_info = validate_app(widget)
    share = app / 'PlugIns' / 'AirLiveShare.appex'
    if not share.is_dir():
        raise ValueError('Missing translation share extension')
    share_info = validate_app(share)
    if (share_info.get('CFBundleIdentifier') != info['CFBundleIdentifier'] + '.share'
        or share_info.get('NSExtension', {}).get('NSExtensionPointIdentifier') != 'com.apple.share-services'
        or any(share_info.get(k) != info.get(k) for k in ('CFBundleVersion', 'CFBundleShortVersionString'))):
        raise ValueError('Share extension does not match the containing app')
    if (widget_info.get('CFBundleIdentifier') != info['CFBundleIdentifier'] + '.control'
        or widget_info.get('NSExtension', {}).get('NSExtensionPointIdentifier') != 'com.apple.widgetkit-extension'
        or any(widget_info.get(k) != info.get(k) for k in ('CFBundleVersion', 'CFBundleShortVersionString'))):
        raise ValueError('Embedded Control Center extension does not match the containing app')
    destination = destination.resolve()
    if destination.is_relative_to(app):
        raise ValueError('Output cannot be inside the application bundle')
    destination.parent.mkdir(parents=True, exist_ok=True)
    prefix = Path('Payload') / app.name
    executables = {app / info['CFBundleExecutable'], widget / widget_info['CFBundleExecutable'],
                   share / share_info['CFBundleExecutable']}
    with zipfile.ZipFile(destination, 'w', zipfile.ZIP_DEFLATED) as archive:
        add_directory(archive, 'Payload')
        add_directory(archive, prefix.as_posix())
        for path in sorted(app.rglob('*')):
            name = (prefix / path.relative_to(app)).as_posix()
            if path.is_symlink():
                if not path.resolve().is_relative_to(app):
                    raise ValueError('Refusing a bundle symlink outside the application')
                entry = zipfile.ZipInfo(name)
                entry.create_system = 3
                entry.external_attr = (stat.S_IFLNK | 0o777) << 16
                archive.writestr(entry, os.readlink(path))
            elif path.is_dir():
                add_directory(archive, name)
            elif path in executables:
                entry = zipfile.ZipInfo.from_file(path, name)
                entry.create_system = 3
                entry.external_attr = (stat.S_IFREG | 0o755) << 16
                entry.compress_type = zipfile.ZIP_DEFLATED
                with path.open('rb') as source, archive.open(entry, 'w') as output:
                    shutil.copyfileobj(source, output)
            elif path.is_file():
                archive.write(path, name)
    with zipfile.ZipFile(destination) as archive:
        if archive.testzip() is not None:
            raise ValueError('IPA integrity check failed')
        for path in executables:
            entry = archive.getinfo((prefix / path.relative_to(app)).as_posix())
            if entry.create_system != 3 or entry.external_attr >> 16 != (stat.S_IFREG | 0o755):
                raise ValueError(f'Expected a Unix executable with mode 0755: {entry.filename}')
    tag = f"v{info['CFBundleShortVersionString']}-build{info['CFBundleVersion']}"
    summary = {
        'artifact': destination.name,
        'release_tag': tag,
        'download_url': release_asset_url(download_base, tag, destination.name),
        'platform': 'iPhoneOS',
        'architecture': 'arm64',
        'signed_for_installation': False,
        'bundle_id': info.get('CFBundleIdentifier'),
        'version': info.get('CFBundleShortVersionString'),
        'build': info.get('CFBundleVersion'),
        'minimum_ios': info.get('MinimumOSVersion'),
        'sha256': hashlib.sha256(destination.read_bytes()).hexdigest(),
        'bytes': destination.stat().st_size,
    }
    if summary['version'] == '0.1.28':
        summary['notes'] = (
            'Choose recognition quality and translation speed independently. Hear successive stable clauses '
            'with supported streaming models. On-device Silero VAD helps filter background noise. '
            'See Listening Diagnostics for timing details. Sign the app and both extensions with your existing team and bundle ID.'
        )
    elif summary['version'] == '0.1.27':
        summary['notes'] = (
            'The assistant opens at full height. Listening defaults to English to Chinese and preserves saved '
            'language choices. Choose shorter clauses for earlier translation or wait for finalized speech. '
            'Both options share the same model and playback settings. Keep both extensions when signing with your existing team and bundle ID.'
        )
    destination.with_suffix('.json').write_text(json.dumps(summary, indent=2) + '\n', encoding='utf-8')
    print(json.dumps(summary, indent=2))


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('app', type=Path)
    parser.add_argument('output', type=Path)
    parser.add_argument('--download-base', default=os.environ.get('AIRLIVE_UPDATE_DOWNLOAD_BASE', DEFAULT_DOWNLOAD_BASE))
    args = parser.parse_args()
    package(args.app, args.output, args.download_base)

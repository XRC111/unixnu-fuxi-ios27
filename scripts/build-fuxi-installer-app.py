#!/usr/bin/env python3
"""Build the built-in FuxiInstaller.app for fuxi iOS 27 (arm64e UIKit).

The app is staged into the GPU addon under applications/FuxiInstaller.app;
the kernel mounts /private/var/ngpu/applications as a union over /Applications
and AppSync (installd/MobileInstallation/FrontBoard + user trust) handles
unsigned or broken IPAs. The ad-hoc signature, entitlements
(com.apple.private.mobileinstall.allowedSPI) and CDHash are recorded in
report.json so the addon trust bundle includes the app executable.
"""
import argparse
import hashlib
import json
import plistlib
import re
import shutil
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
APP_NAME = 'FuxiInstaller'
BUNDLE_ID = 'org.unixnu.fuxi.installer'


def run(*args, capture=False):
    return subprocess.run([str(a) for a in args], check=True, capture_output=capture, text=capture)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--output', type=Path, required=True,
                        help='Output directory; writes FuxiInstaller.app and report.json')
    args = parser.parse_args()
    output = args.output.expanduser().resolve()
    output.mkdir(parents=True, exist_ok=True)
    app = output / (APP_NAME + '.app')
    if app.exists():
        shutil.rmtree(app)
    app.mkdir(parents=True)

    sdk = run('xcrun', '--sdk', 'iphoneos', '--show-sdk-path', capture=True).stdout.strip()
    if not Path(sdk).is_dir():
        raise SystemExit(f'iPhoneOS SDK not found: {sdk}')

    # Info.plist and resources: keep the checked-in recipe, validate the keys LaunchServices needs.
    info = plistlib.loads((ROOT / 'installer' / 'Info.plist').read_bytes())
    if info.get('CFBundleIdentifier') != BUNDLE_ID or info.get('CFBundleExecutable') != APP_NAME:
        raise SystemExit('installer/Info.plist no longer names FuxiInstaller / ' + BUNDLE_ID)
    (app / 'Info.plist').write_bytes(plistlib.dumps(info, fmt=plistlib.FMT_XML, sort_keys=False))
    (app / 'PkgInfo').write_text('APPL????', encoding='ascii')
    for icon in ('AppIcon60x60@2x.png', 'AppIcon60x60@3x.png'):
        shutil.copyfile(ROOT / 'installer' / 'icons' / icon, app / icon)

    executable = app / APP_NAME
    flags = [
        '-target', 'arm64e-apple-ios17.0', '-isysroot', sdk,
        '-fobjc-arc', '-fblocks', '-O2', '-g0',
        '-Wall', '-Wextra', '-Werror', '-Wno-unused-parameter',
        '-Wno-deprecated-declarations',
        '-I', str(ROOT / 'installer'),
    ]
    run('xcrun', 'clang', *flags, ROOT / 'installer' / 'FuxiInstaller.m',
        '-framework', 'UIKit', '-framework', 'Foundation', '-framework', 'CoreGraphics',
        '-lz', '-o', executable)
    executable.chmod(0o755)

    entitlements = ROOT / 'installer' / 'FuxiInstaller.entitlements'
    run('codesign', '--force', '--sign', '-', '--pagesize', '4096',
        '--identifier', BUNDLE_ID, '--entitlements', entitlements, app)
    run('codesign', '--verify', '--strict', app)
    info_text = run('codesign', '-d', '--verbose=4', app, capture=True).stderr
    match = re.search(r'^CDHash=(.+)$', info_text, re.M)
    if not match:
        raise SystemExit('codesign reported no CDHash for ' + str(app))

    report = {
        'app': str(app),
        'app_bytes': sum(p.stat().st_size for p in app.rglob('*') if p.is_file()),
        'bundle_id': BUNDLE_ID,
        'cdhash': match.group(1).strip(),
        'executable_sha256': hashlib.sha256(executable.read_bytes()).hexdigest(),
        'executable_bytes': executable.stat().st_size,
        'entitlements': plistlib.loads(entitlements.read_bytes()),
        'sdk': sdk,
    }
    (output / 'report.json').write_text(json.dumps(report, indent=2) + '\n')
    print(f'PASS: built {app} ({report["executable_bytes"]} bytes, cdhash {report["cdhash"]})')


if __name__ == '__main__':
    try:
        main()
    except subprocess.CalledProcessError as error:
        sys.stderr.write((error.stdout or '') + (error.stderr or ''))
        raise

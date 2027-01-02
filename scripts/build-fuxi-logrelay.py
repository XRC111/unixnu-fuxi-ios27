#!/usr/bin/env python3
"""Build the rate-limited fuxi-logrelay binary to replace the prebuilt fuxi-logdump in the addon.

Staged at wifi-bin/fuxi-logdump (same launchd job org.unixnu.fuxi.logdump, same path /usr/libexec/fuxi-logdump);
the addon hash pass then records this binary's CDHash in owner-trust.bundle automatically.
"""
import argparse
import hashlib
import json
import plistlib
import re
import subprocess
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
IDENT = 'org.unixnu.fuxi.logdump'


def run(*args, capture=False):
    return subprocess.run([str(a) for a in args], check=True, capture_output=capture, text=capture)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--output', type=Path, required=True)
    args = parser.parse_args()
    out = args.output.expanduser().resolve()
    bin_dir = out / 'bin'
    bin_dir.mkdir(parents=True, exist_ok=True)

    sdk = run('xcrun', '--sdk', 'iphoneos', '--show-sdk-path', capture=True).stdout.strip()
    exe = bin_dir / 'fuxi-logdump'
    flags = [
        '-target', 'arm64e-apple-ios17.0', '-isysroot', sdk,
        '-fobjc-arc', '-fblocks', '-O2', '-g0',
        '-Wall', '-Wextra', '-Werror', '-Wno-unused-parameter',
        '-Wno-deprecated-declarations',
    ]
    run('xcrun', 'clang', *flags, ROOT / 'package' / 'fuxi-logrelay.m',
        '-framework', 'Foundation', '-o', exe)
    exe.chmod(0o755)

    ent = {
        'com.apple.diagnosticd.diagnostic': True,
        'com.apple.private.logging.diagnostic': True,
        'com.apple.private.logging.stream': True,
        'com.apple.private.security.no-container': True,
        'platform-application': True,
    }
    ent_file = out / 'ent.plist'
    ent_file.write_bytes(plistlib.dumps(ent, fmt=plistlib.FMT_XML, sort_keys=True))
    run('codesign', '--force', '--sign', '-', '--pagesize', '4096',
        '--identifier', IDENT, '--entitlements', ent_file, exe)
    run('codesign', '--verify', '--strict', exe)

    data = exe.read_bytes()
    if data[:4] != b'\xcf\xfa\xed\xfe':
        raise SystemExit('fuxi-logrelay did not produce a thin arm64 Mach-O')
    # codesign prints metadata to stderr even when exit code is 0.
    proc = subprocess.run(['codesign', '-d', '--verbose=4', str(exe)],
                          check=True, capture_output=True, text=True)
    text = proc.stderr or ''
    m = re.search(r'^CDHash=(.+)$', text, re.M)
    report = {
        'executable': str(exe),
        'bytes': len(data),
        'sha256': hashlib.sha256(data).hexdigest(),
        'cdhash': m.group(1).strip() if m else '',
        'identifier': IDENT,
        'entitlements': ent,
    }
    (out / 'report.json').write_text(json.dumps(report, indent=2) + '\n')
    print(f"PASS: built rate-limited fuxi-logdump ({report['bytes']} bytes, cdhash {report['cdhash']})")


if __name__ == '__main__':
    main()

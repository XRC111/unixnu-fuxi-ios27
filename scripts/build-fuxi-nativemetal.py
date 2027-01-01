#!/usr/bin/env python3
"""Build the fuxi NativeMetal iOS 27 arm64e Metal plugin bundle (NativeAdrenoMetalNM.bundle).

NativeMetal translates Apple Metal AIR bytecode directly to Adreno ir3/PM4 (UniXNU/NativeMetal
@ 24d1597 plus upstream-patches/NativeMetal.patch), instead of m2v's Metal -> Vulkan/Turnip path.
It is packaged as NativeAdrenoMetalNM.bundle (inside: executable 'NativeAdrenoMetal', matching
Info.plist CFBundleExecutable, NSPrincipalClass NativeAdrenoMetalDevice), which GpuPowerProbe
selects when boot-arg gpu-nm=1 (NativeAdrenoMetal.bundle m2v remains selected by gpu-nm=0).

Run AFTER UniXNU's build_plugin('ios27') so Mesa (.cache/mesa-work and build/mesa-tu-ios27)
and libnative_metal_v2_ffi prerequisites are present.
"""
import argparse
import concurrent.futures
import json
import os
import shutil
import subprocess
import sys
from pathlib import Path

NM_REPO = 'https://github.com/UniXNU/NativeMetal.git'
NM_PIN = '24d15979cf470f90b312c2c5db42f41a80638e0b'

INFO_PLIST = '''<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
\t<key>CFBundleExecutable</key>
\t<string>NativeAdrenoMetal</string>
\t<key>CFBundleIdentifier</key>
\t<string>org.blu-sharky.NativeAdrenoMetal</string>
\t<key>CFBundlePackageType</key>
\t<string>BNDL</string>
\t<key>CFBundleShortVersionString</key>
\t<string>1</string>
\t<key>CFBundleVersion</key>
\t<string>1</string>
\t<key>MinimumOSVersion</key>
\t<string>27.0</string>
\t<key>NSPrincipalClass</key>
\t<string>NativeAdrenoMetalDevice</string>
</dict>
</plist>
'''


def run(cmd, cwd=None, env=None):
    cmd = [str(c) for c in cmd]
    r = subprocess.run(cmd, cwd=str(cwd) if cwd else None, env=env, capture_output=True, text=True)
    if r.returncode != 0:
        raise RuntimeError('command failed (%d): %s\n--- stdout ---\n%s\n--- stderr ---\n%s'
                           % (r.returncode, ' '.join(cmd), r.stdout[-3000:], r.stderr[-4000:]))
    return r.stdout


def checkout_nativemetal(nm_dir: Path, patch_file: Path):
    if nm_dir.exists():
        shutil.rmtree(nm_dir)
    run(['git', 'clone', '--no-checkout', NM_REPO, nm_dir])
    run(['git', '-C', nm_dir, 'fetch', '--depth', '1', 'origin', NM_PIN])
    run(['git', '-C', nm_dir, 'checkout', '--detach', NM_PIN])
    run(['git', '-C', nm_dir, 'apply', '--check', '--whitespace=nowarn', patch_file])
    run(['git', '-C', nm_dir, 'apply', '--whitespace=nowarn', patch_file])


def build_rust_ffi(nm_dir: Path, work: Path, env_base: dict) -> Path:
    target_dir = work / 'cargo-target'
    linker = work / 'clang-ios-linker.sh'
    linker.write_text(
        '#!/bin/sh\n'
        'SDK="$(xcrun --sdk iphoneos --show-sdk-path)"\n'
        'exec xcrun clang -target arm64e-apple-ios27.0 -isysroot "$SDK" "$@"\n',
        encoding='utf-8',
    )
    linker.chmod(0o755)
    env = dict(env_base)
    env.update({
        'RUSTUP_TOOLCHAIN': '1.98.0',
        'RUSTC_BOOTSTRAP': '1',
        'CARGO_TARGET_ARM64E_APPLE_IOS_LINKER': str(linker),
        'CARGO_TARGET_ARM64E_APPLE_IOS_AR': '/usr/bin/ar',
        'CARGO_TARGET_DIR': str(target_dir),
    })
    run([
        'cargo', 'build', '--release', '--target', 'arm64e-apple-ios',
        '-p', 'native-metal-v2-ffi', '-Z', 'build-std=std,panic_abort',
        '--manifest-path', nm_dir / 'Cargo.toml', '--target-dir', target_dir,
    ], env=env)
    ffi = target_dir / 'arm64e-apple-ios/release/libnative_metal_v2_ffi.a'
    if not ffi.is_file():
        raise RuntimeError(f'Rust FFI staticlib not produced: {ffi}')
    return ffi


def build_bundle(unixnu: Path, repo_dir: Path, nm_dir: Path, ffi: Path, out_parent: Path, env: dict) -> Path:
    nm_inc_dir = repo_dir / 'scripts/nativemetal'
    mesa_src = unixnu / '.cache/mesa-work'
    mesa_bld = unixnu / 'build/mesa-tu-ios27'
    for required in (mesa_src, mesa_bld):
        if not required.is_dir():
            raise RuntimeError(f'Mesa prerequisite missing (build_plugin(ios27) must run first): {required}')

    out = out_parent / 'out-fox'
    obj = out / 'obj'
    obj.mkdir(parents=True, exist_ok=True)

    sdk = subprocess.check_output(['xcrun', '--sdk', 'iphoneos', '--show-sdk-path'], text=True).strip()
    tgt = ['-target', 'arm64e-apple-ios27.0', '-isysroot', sdk]

    clangpp = subprocess.check_output(['xcrun', '--sdk', 'iphoneos', '--find', 'clang++'], text=True).strip()
    clang = subprocess.check_output(['xcrun', '--sdk', 'iphoneos', '--find', 'clang'], text=True).strip()

    base = [clangpp, '-std=c++20', *tgt, '-ferror-limit=0',
            f'-I{nm_inc_dir}/compat', '-O2', '-g',
            '-Wno-missing-field-initializers', '-Wno-deprecated-declarations',
            f'-I{nm_dir}/schema/include', f'-I{nm_dir}/cpp/pm4-a740/include',
            f'-I{nm_dir}/cpp/pm4-a740/third_party/mesa-registers/generated',
            f'-I{nm_dir}/objc/NativeAdrenoMetalV2', f'-I{nm_dir}/cpp/air-to-nir/include']

    mesa = [clangpp, '-std=c++20', *tgt, '-O2', '-g',
            '-DHAVE_FUNC_ATTRIBUTE_PACKED=1', '-DNM_AIR_HAS_MESA=1', '-DNDEBUG',
            '-DUTIL_ARCH_LITTLE_ENDIAN=1', '-DUTIL_ARCH_BIG_ENDIAN=0',
            '-DHAVE_PTHREAD=1', '-DHAVE_TIMESPEC_GET=1', '-DHAVE_STRUCT_TIMESPEC=1',
            f'-I{nm_dir}/cpp/air-to-nir/include', f'-I{nm_dir}/cpp/air-to-nir/src']
    for s in ('include', 'src', 'src/compiler', 'src/compiler/nir', 'src/freedreno', 'src/freedreno/common', 'src/freedreno/ir3'):
        mesa += ['-isystem', str(mesa_src / s)]
    for s in ('src', 'src/compiler', 'src/compiler/nir', 'src/freedreno/ir3', 'src/freedreno/isa'):
        mesa += ['-isystem', str(mesa_bld / s)]

    jobs = []
    for s in ('ib_writer', 'emitter', 'sysmem_3d', 'gmem_a740', 'ubwc_a740', 'descriptors_a740'):
        jobs.append((f'pm4_{s}', base + ['-c', nm_dir / f'cpp/pm4-a740/src/{s}.cpp', '-o', obj / f'pm4_{s}.o'], env))
    for s in ('mtlb_parser', 'bitcode_reader', 'air_metadata', 'air_to_nir', 'ir3_pipeline', 'air_to_nir_cabi', 'air_cache'):
        jobs.append((f'air_{s}', mesa + ['-c', nm_dir / f'cpp/air-to-nir/src/{s}.cpp', '-o', obj / f'air_{s}.o'], env))
    jobs.append(('RustPacBoundary', [clang, *tgt, '-O2', '-g', '-c', nm_dir / 'objc/NativeAdrenoMetalV2/RustPacBoundary.c', '-o', obj / 'RustPacBoundary.o'], env))

    mm = (nm_dir / 'objc/NativeAdrenoMetalV2/NativeAdrenoMetalV2.mm').read_text(encoding='utf-8')
    # Shader cache directory setup (same proven r643/r404 layout as build-fox.py; kernel patch
    # fuxi-metal-cache-access grants sandbox/MAC access and BootWatchdogPolicy pre-creates 0777 dirs):
    mm += '''
__attribute__((constructor)) static void fuxi_nm_cache_dir(void) {
    const char *pn = getprogname();
    if (!pn || getenv("NATIVE_METAL_CACHE_DIR")) return;
    if (!strcmp(pn, "cameracaptured")) {
        setenv("NATIVE_METAL_CACHE_DIR", "/private/var/mobile/Library/Caches/org.unixnu.metal/cameracaptured-air-cache", 0);
        return;
    }
    if (strcmp(pn, "backboardd") && strcmp(pn, "SpringBoard")) {
        NSString *home = NSHomeDirectory();
        if ([home containsString:@"/Containers/Data/"])
            setenv("NATIVE_METAL_CACHE_DIR", [home stringByAppendingPathComponent:@"Library/Caches/org.unixnu.metal/NativeAdrenoMetalV2-air-cache"].fileSystemRepresentation, 0);
        return;
    }
    setenv("NATIVE_METAL_CACHE_DIR", "/private/var/mobile/Library/Caches/org.unixnu.metal/NativeAdrenoMetalV2-air-cache", 0);
}
'''
    for inc in ('fx-bgra.inc', 'fx-backlight.inc', 'fx-als.inc', 'fx-rotate.inc', 'fx-clockquad.inc'):
        p = str((nm_inc_dir / inc).resolve()).replace('\\', '/')
        mm += f'\n#include "{p}"\n'

    mm_path = out / 'src/NativeAdrenoMetalV2.mm'
    mm_path.parent.mkdir(parents=True, exist_ok=True)
    mm_path.write_text(mm, encoding='utf-8')
    jobs.append(('NativeAdrenoMetalV2', base + ['-fobjc-arc', '-c', mm_path, '-o', obj / 'NativeAdrenoMetalV2.o'], env))

    def build_one(j):
        name, cmd, jenv = j
        log_file = out / f'{name}.log'
        r = subprocess.run([str(c) for c in cmd], capture_output=True, text=True, env=jenv)
        log_file.write_text((r.stdout or '') + (r.stderr or ''), encoding='utf-8', errors='replace')
        if r.returncode != 0:
            return name, (r.stderr or '')[-2500:]
        return name, None

    print(f'Compiling {len(jobs)} NativeMetal translation units with 8 workers...', flush=True)
    with concurrent.futures.ThreadPoolExecutor(8) as pool:
        results = list(pool.map(build_one, jobs))
    bad = [(n, err) for n, err in results if err]
    if bad:
        for n, err in bad:
            print(f'=== FAILED {n} ===\n{err}', file=sys.stderr)
        raise RuntimeError(f'{len(bad)} NativeMetal translation units failed to compile')

    # PAC symbol renaming for Rust staticlib (Rust's C++ callbacks / libc imports via PAC trampolines)
    pac_renames = {
        '_pthread_create': '_nmb_pac_pthread_create', '__tlv_atexit': '_nmb_pac_tlv_atexit',
        '_atexit': '_nmb_pac_atexit', '___cxa_atexit': '_nmb_pac_cxa_atexit',
        '__dyld_register_func_for_add_image': '_nmb_pac_dyld_register_func_for_add_image',
        '__Unwind_Backtrace': '_nmb_pac_Unwind_Backtrace', '_dlsym': '_nmb_pac_dlsym',
    }
    objcopy = shutil.which('llvm-objcopy', path=env.get('PATH')) or 'llvm-objcopy'
    pac_a = out / 'libnative_metal_v2_ffi_pac.a'
    run([objcopy, *[f'--redefine-sym={a}={b}' for a, b in pac_renames.items()], ffi, pac_a], env=env)

    mesa_libs = [
        'src/freedreno/ir3/libfreedreno_ir3.a', 'src/freedreno/isa/libir3encode.a', 'src/freedreno/isa/libir3decode.a',
        'src/freedreno/common/libfreedreno_common.a', 'src/compiler/nir/libnir.a', 'src/compiler/isaspec/libisaspec.a',
        'src/compiler/libcompiler.a', 'src/util/libmesa_util.a', 'src/c11/impl/libmesa_util_c11.a', 'src/util/libmesa_util_simd.a',
        'src/util/blake3/libblake3.a',
    ]
    missing_libs = [l for l in mesa_libs if not (mesa_bld / l).is_file()]
    if missing_libs:
        # fallback: locate by basename under mesa_bld
        found_map = {}
        for l in missing_libs:
            cand = list(mesa_bld.rglob(Path(l).name))
            if cand:
                found_map[l] = cand[0]
        mesa_libs_resolved = [(mesa_bld / l) if (mesa_bld / l).is_file() else found_map.get(l, mesa_bld / l) for l in mesa_libs]
    else:
        mesa_libs_resolved = [(mesa_bld / l) for l in mesa_libs]

    exe = out / 'NativeAdrenoMetal'
    map_file = out / 'NativeAdrenoMetal.map'
    link_cmd = [
        clangpp, *tgt, '-bundle', '-o', exe, *sorted(obj.glob('*.o')), pac_a,
        *mesa_libs_resolved, '-lz', '-lobjc', '-Wl,-dead_strip', f'-Wl,-map,{map_file}',
        *sum([['-framework', f] for f in ('Foundation', 'Metal', 'IOSurface', 'IOKit', 'OSLog', 'CoreFoundation')], []),
    ]
    run(link_cmd, env=env)
    run([sys.executable, unixnu / 'scripts/rust-pac-rewrite.py', exe, map_file, pac_a.name], env=env)
    run(['strip', '-x', exe], env=env)
    # Validate arm64e Mach-O
    lipo_info = run(['lipo', '-info', exe]).strip()
    print('NativeMetal binary lipo info:', lipo_info, 'size:', exe.stat().st_size, flush=True)
    if 'arm64e' not in lipo_info:
        raise RuntimeError('NativeMetal binary is not arm64e: ' + lipo_info)

    # Assemble NativeAdrenoMetalNM.bundle with executable named NativeAdrenoMetal (matches pack-fox.sh layout)
    bundle_dir = out_parent / 'NativeAdrenoMetalNM.bundle'
    if bundle_dir.exists():
        shutil.rmtree(bundle_dir)
    bundle_dir.mkdir(parents=True)
    shutil.copy2(exe, bundle_dir / 'NativeAdrenoMetal')
    (bundle_dir / 'NativeAdrenoMetal').chmod(0o755)
    (bundle_dir / 'Info.plist').write_text(INFO_PLIST, encoding='utf-8')
    run(['codesign', '--force', '--sign', '-', '--pagesize', '4096', bundle_dir], env=env)
    run(['codesign', '--verify', '--strict', bundle_dir], env=env)
    return bundle_dir


def main():
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument('--unixnu', type=Path, required=True)
    ap.add_argument('--out-dir', type=Path, required=True, help='Directory to place NativeAdrenoMetalNM.bundle into')
    ap.add_argument('--work-dir', type=Path, default=None, help='Scratch build directory (default: alongside out-dir)')
    args = ap.parse_args()

    unixnu = args.unixnu.expanduser().resolve()
    repo_dir = Path(__file__).resolve().parents[1]
    out_dir = args.out_dir.expanduser().resolve()
    out_dir.mkdir(parents=True, exist_ok=True)
    work = (args.work_dir.expanduser().resolve() if args.work_dir else out_dir / '_nm_work')
    work.mkdir(parents=True, exist_ok=True)

    env = dict(os.environ)
    extra_paths = [str(Path.home() / '.cargo/bin'), '/opt/homebrew/opt/llvm/bin', '/opt/homebrew/opt/bison/bin']
    env['PATH'] = ':'.join(extra_paths) + ':' + env.get('PATH', '')

    nm_dir = work / 'foxnm'
    print(f'Checking out {NM_REPO} @ {NM_PIN} and applying NativeMetal.patch...', flush=True)
    checkout_nativemetal(nm_dir, repo_dir / 'upstream-patches/NativeMetal.patch')

    print('Building Rust native-metal-v2-ffi (arm64e-apple-ios, build-std)...', flush=True)
    ffi = build_rust_ffi(nm_dir, work, env)

    print('Compiling and linking NativeAdrenoMetal bundle...', flush=True)
    bundle = build_bundle(unixnu, repo_dir, nm_dir, ffi, out_dir, env)
    print('NativeMetal bundle ready:', bundle, flush=True)
    (out_dir / 'nativemetal-build.json').write_text(json.dumps({'pin': NM_PIN, 'bundle': str(bundle)}, indent=2), encoding='utf-8')


if __name__ == '__main__':
    main()

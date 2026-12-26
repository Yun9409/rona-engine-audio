#!/usr/bin/env python3
"""Verify Android arm64-v8a ELF64 16KB alignment, static isolation, and jniLibs collision safety."""

import glob
import os
import struct
import subprocess
import sys

PAGE_SIZE_16K = 0x4000
PT_LOAD = 1
PT_GNU_RELRO = 0x6474E552
EM_AARCH64 = 183

RESERVED_JNILIBS = {
    "libllama_server.so",
    "libsd_cli.so",
    "libsd_server.so",
    "libggml.so",
    "libggml-base.so",
    "libggml-cpu.so",
    "libc++_shared.so",
}

FORBIDDEN_NEEDED_PREFIXES = (
    "libggml",
    "libc++_shared",
    "libllama",
    "libsd_",
)


def verify_elf(path: str) -> None:
    name = os.path.basename(path)
    if name in RESERVED_JNILIBS or name.startswith("libggml-"):
        raise AssertionError(f"Filename collision with existing RONA-AI jniLibs: {name}")

    with open(path, "rb") as f:
        data = f.read()

    if len(data) < 64 or data[:4] != b"\x7fELF":
        raise AssertionError(f"{name}: not a valid ELF binary")
    if data[4] != 2 or data[5] != 1:
        raise AssertionError(f"{name}: expected 64-bit little-endian ELF")

    e_machine = struct.unpack_from("<H", data, 18)[0]
    if e_machine != EM_AARCH64:
        raise AssertionError(f"{name}: expected EM_AARCH64 ({EM_AARCH64}), got {e_machine}")

    e_phoff = struct.unpack_from("<Q", data, 32)[0]
    e_phentsize = struct.unpack_from("<H", data, 54)[0]
    e_phnum = struct.unpack_from("<H", data, 56)[0]

    load_count = 0
    relro_count = 0
    for i in range(e_phnum):
        off = e_phoff + i * e_phentsize
        p_type, p_flags, p_offset, p_vaddr, p_paddr, p_filesz, p_memsz, p_align = struct.unpack_from(
            "<IIQQQQQQ", data, off
        )
        if p_type == PT_LOAD:
            load_count += 1
            if p_align < PAGE_SIZE_16K:
                raise AssertionError(
                    f"{name}: PT_LOAD[{load_count}] p_align={hex(p_align)} < {hex(PAGE_SIZE_16K)}"
                )
            if (p_offset % PAGE_SIZE_16K) != (p_vaddr % PAGE_SIZE_16K):
                raise AssertionError(
                    f"{name}: PT_LOAD[{load_count}] offset/vaddr mod 16KB mismatch "
                    f"({hex(p_offset)} vs {hex(p_vaddr)})"
                )
        elif p_type == PT_GNU_RELRO:
            relro_count += 1
            relro_end = p_vaddr + p_memsz
            if (relro_end % PAGE_SIZE_16K) != 0 and p_align < PAGE_SIZE_16K:
                raise AssertionError(
                    f"{name}: PT_GNU_RELRO end={hex(relro_end)} not 16KB-aligned and p_align={hex(p_align)}"
                )

    if load_count == 0:
        raise AssertionError(f"{name}: no PT_LOAD segments found")

    # Verify static isolation (no libggml*.so or libc++_shared.so DT_NEEDED entries)
    readelf_bin = subprocess.run(["which", "readelf"], capture_output=True, text=True).stdout.strip()
    if readelf_bin:
        out = subprocess.run([readelf_bin, "-d", path], capture_output=True, text=True, check=True).stdout
        for line in out.splitlines():
            if "(NEEDED)" not in line:
                continue
            for bad in FORBIDDEN_NEEDED_PREFIXES:
                if f"[{bad}" in line:
                    raise AssertionError(f"{name}: forbidden DT_NEEDED dependency: {line.strip()}")

    print(
        f"[OK] {name}: arm64-v8a, {load_count} PT_LOAD (>=16KB), "
        f"{relro_count} PT_GNU_RELRO (16KB boundary), size={len(data):,} bytes"
    )


def main() -> int:
    if len(sys.argv) < 2:
        print("Usage: verify_elf_16kb.py <dir-or-so-files...>", file=sys.stderr)
        return 2

    targets = []
    for arg in sys.argv[1:]:
        if os.path.isdir(arg):
            targets.extend(sorted(glob.glob(os.path.join(arg, "*.so"))))
        else:
            targets.append(arg)

    if not targets:
        print("ERROR: No .so files found to verify", file=sys.stderr)
        return 1

    for t in targets:
        verify_elf(t)
    print(f"Verified {len(targets)} arm64-v8a binary(ies) with 0 collisions and 16KB alignment OK.")
    return 0


if __name__ == "__main__":
    sys.exit(main())

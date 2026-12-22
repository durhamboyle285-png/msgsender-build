#!/usr/bin/env python3
"""Run the downloaded iOS toolchain on Bionic without upgrading system glibc.

Extract verified Ubuntu Focal runtime packages privately inside the toolchain,
then wrap its ELF executables with that runtime's loader. System libraries stay intact.
"""
import hashlib
import lzma
import os
from pathlib import Path
import shlex
import subprocess
import tempfile
import urllib.request


def main():
    toolchain = Path(os.environ.get("THEOS", str(Path.home() / "theos"))) / "toolchain/linux"
    runtime = toolchain / "ubuntu20-runtime"
    loader = runtime / "lib/x86_64-linux-gnu/ld-2.31.so"
    base = "https://archive.ubuntu.com/ubuntu/"
    if not loader.exists():
        index = urllib.request.urlopen(base + "dists/focal-updates/main/binary-amd64/Packages.xz", timeout=60).read()
        wanted = {"libc6", "libstdc++6", "libgcc-s1", "libtinfo6"}
        with tempfile.TemporaryDirectory(prefix="msgsender-runtime-") as scratch:
            for stanza in lzma.decompress(index).decode().split("\n\n"):
                fields = dict(line.split(": ", 1) for line in stanza.splitlines() if ": " in line and not line.startswith(" "))
                if fields.get("Package") not in wanted:
                    continue
                name = fields["Package"]
                print("Private toolchain runtime:", name, fields["Version"], flush=True)
                data = urllib.request.urlopen(base + fields["Filename"], timeout=60).read()
                if hashlib.sha256(data).hexdigest() != fields["SHA256"]:
                    raise RuntimeError("Package checksum mismatch: " + name)
                package = Path(scratch) / (name + ".deb")
                package.write_bytes(data)
                subprocess.run(["dpkg-deb", "-x", str(package), str(runtime)], check=True)
                wanted.remove(name)
            if wanted:
                raise RuntimeError("Missing runtime packages: " + repr(wanted))
    library_path = ":".join(str(p) for p in [runtime / "lib/x86_64-linux-gnu", runtime / "usr/lib/x86_64-linux-gnu", toolchain / "iphone/lib", toolchain / "host/lib"])
    for directory in [toolchain / "iphone/bin", toolchain / "host/bin"]:
        if not directory.exists():
            continue
        for binary in directory.iterdir():
            if binary.is_symlink() or not binary.is_file() or binary.name.endswith(".real"):
                continue
            with binary.open("rb") as source:
                is_elf = source.read(4) == b"\x7fELF"
            real = binary.with_name(binary.name + ".real")
            if not is_elf and not real.exists():
                continue
            if is_elf:
                binary.rename(real)
            extra = ""
            if binary.name in {"clang", "clang-11"}:
                # /proc/self/exe points to the private loader; preserve Clang's builtin headers.
                extra = " -resource-dir " + shlex.quote(str(toolchain / "iphone/lib/clang/11.1.0"))
            binary.write_text("#!/bin/bash\nexec " + shlex.quote(str(loader)) + " --library-path " +
                              shlex.quote(library_path) + " " + shlex.quote(str(real)) + extra + ' "$@"\n')
            binary.chmod(0o755)
    subprocess.run([str(toolchain / "iphone/bin/clang"), "--version"], check=True)


if __name__ == "__main__":
    main()

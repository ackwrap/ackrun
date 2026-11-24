#!/usr/bin/env python3
"""Extract only Ackwrap's SSR implementation, without patching sing-box."""

import argparse
import shutil
import subprocess
import tempfile
from pathlib import Path


HERE = Path(__file__).resolve().parent
PINNED_PATCH = HERE.parents[2] / "sing-box-wrap/patches/0004-shadowsocksr-outbound.patch"
OUTPUT = HERE / "internal/patchssr"
UPSTREAM_IMPORT = b'"github.com/sagernet/sing-box/transport/clashssr/'
LOCAL_IMPORT = b'"github.com/ackwrap/ackrun/experiments/embedded-ssr/internal/patchssr/transport/clashssr/'


def prepare(patch: Path) -> int:
    with tempfile.TemporaryDirectory(prefix="ackwrap-ssr-src-") as directory:
        stage = Path(directory)
        subprocess.run(
            [
                "git",
                "apply",
                "--include=protocol/shadowsocksr/**",
                "--include=transport/clashssr/**",
                str(patch.resolve(strict=True)),
            ],
            cwd=stage,
            check=True,
        )
        if not (stage / "protocol/shadowsocksr/outbound.go").is_file() or not (
            stage / "transport/clashssr/shadowstream/cipher.go"
        ).is_file():
            raise ValueError("patch did not produce both the SSR outbound and its transport")

        sources = {}
        for source in sorted(stage.rglob("*.go")):
            data = source.read_bytes().replace(UPSTREAM_IMPORT, LOCAL_IMPORT)
            source.write_bytes(data)
            sources[source.relative_to(stage)] = data
        if OUTPUT.exists():
            existing = {
                source.relative_to(OUTPUT): source.read_bytes()
                for source in OUTPUT.rglob("*")
                if source.is_file()
            }
            if existing != sources:
                raise ValueError(f"generated files differ; move {OUTPUT} aside before regenerating")
        else:
            shutil.copytree(stage, OUTPUT)
        return len(sources)


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--patch", type=Path, default=PINNED_PATCH)
    args = parser.parse_args()
    try:
        count = prepare(args.patch)
    except (OSError, ValueError, subprocess.CalledProcessError) as error:
        parser.exit(1, f"SSR preparation failed: {error}\n")
    print(f"Prepared {count} SSR source files; upstream sing-box was not modified.")


if __name__ == "__main__":
    main()

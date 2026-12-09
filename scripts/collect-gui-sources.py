#!/usr/bin/env python3
"""Collect corresponding source for the exact Homebrew tools bundled in a GUI build."""
import hashlib
import re
import shutil
import subprocess
import sys
import tarfile
import tempfile
from pathlib import Path

FORMULAS = ("squashfs", "zstd", "lzo", "lz4", "xz")
ROOT = Path(__file__).resolve().parent.parent


def run(*args):
    return subprocess.check_output(args, text=True).strip()


def first(pattern, text):
    match = re.search(pattern, text, re.MULTILINE)
    if not match:
        raise ValueError(f"Missing source metadata: {pattern}")
    return match.group(1)


def download(url, digest, output):
    subprocess.run(["curl", "-fL", "--retry", "2", "--connect-timeout", "15",
                    "--max-time", "180", "-o", str(output), url], check=True)
    if hashlib.sha256(output.read_bytes()).hexdigest() != digest:
        raise ValueError(f"Checksum mismatch: {output.name}")


def main():
    if len(sys.argv) != 2:
        raise SystemExit("Usage: collect-gui-sources.py <output.tar.gz>")
    output = Path(sys.argv[1]).resolve()
    output.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix="tunlet-gui-sources-") as work:
        base = Path(work) / "tunlet-gui-third-party-sources"
        base.mkdir()
        versions = []
        for formula in FORMULAS:
            prefix = Path(run("brew", "--prefix", formula))
            version = run("brew", "list", "--versions", formula)
            versions.append(version)
            directory = base / formula
            directory.mkdir()
            recipe = prefix / ".brew" / f"{formula}.rb"
            text = recipe.read_text()
            shutil.copy2(recipe, directory)
            url = first(r'^  url "([^"]+)"', text)
            digest = first(r'^  sha256 "([a-f0-9]{64})"', text)
            name = url.rsplit("/", 1)[-1].split("?", 1)[0]
            if not re.fullmatch(r"[A-Za-z0-9._+-]+", name):
                raise ValueError("Unexpected archive name")
            download(url, digest, directory / name)
            # Capture all explicit Homebrew source patches; fail for unknown patch forms.
            patches = re.findall(r'^  patch do\n(.*?)^  end$', text, re.MULTILINE | re.DOTALL)
            if len(patches) != len(re.findall(r'^  patch\b', text, re.MULTILINE)):
                raise ValueError(f"Unsupported patch form in {recipe}")
            for index, patch in enumerate(patches):
                url = first(r'^    url "([^"]+)"', patch)
                digest = first(r'^    sha256 "([a-f0-9]{64})"', patch)
                download(url, digest, directory / f"homebrew-{index + 1}.patch")
            licenses = sorted(p for p in prefix.iterdir() if p.is_file() and
                              p.name.lower().startswith(("license", "copying", "copyright")))
            if not licenses:
                raise ValueError(f"No license files found for {formula}")
            for license_file in licenses:
                shutil.copy2(license_file, directory)
        (base / "versions.txt").write_text("\n".join(versions) + "\n")
        shutil.copy2(ROOT / "scripts/bundle-gui-tools.sh", base)
        (base / "README.txt").write_text(
            "Corresponding upstream source archives, Homebrew build recipes and patches "
            "for the compression tools bundled with Tunlet. Each archive was checked "
            "against the SHA-256 in the installed recipe. The included shell script "
            "relocates the resulting tools and libraries into the application. "
            "The licenses in each directory apply to its component.\n")
        with tarfile.open(output, "w:gz") as archive:
            archive.add(base, arcname=base.name)
    print(output)


if __name__ == "__main__":
    main()

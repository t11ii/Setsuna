"""Stage the licenses supplied with the linked MuPDF distribution and Rust crates."""
import re
import shutil
import sys
from pathlib import Path

mupdf, crates, destination = map(Path, sys.argv[1:])
notice = re.compile(r"^(licen[cs]e|copying|notice)([._-].*)?$", re.I)


def copy_license(source, target):
    target.parent.mkdir(parents=True, exist_ok=True)
    shutil.copyfile(source, target)


copy_license(mupdf / "COPYING", destination / "mupdf/COPYING")
for parent in (mupdf / "thirdparty", mupdf / "resources/fonts"):
    for component in parent.iterdir():
        if component.is_dir():
            for path in component.iterdir():
                if path.is_file() and notice.match(path.name):
                    copy_license(path, destination / "mupdf" / path.relative_to(mupdf))
for relative in ("thirdparty/libjpeg/README", "thirdparty/freetype/docs/FTL.TXT",
                 "thirdparty/freetype/docs/GPLv2.TXT", "resources/fonts/urw/OFL.txt",
                 "resources/fonts/sil/OFL.txt"):
    copy_license(mupdf / relative, destination / "mupdf" / relative)
for crate in crates.iterdir():
    if crate.is_dir():
        for path in crate.iterdir():
            if path.is_file() and notice.match(path.name):
                copy_license(path, destination / "rust" / crate.name / path.name)

# The alloc-stdlib crate is a subdirectory of rust-alloc-no-stdlib. Its package
# metadata declares the repository's BSD license; the sibling crate ships it.
stdlib = destination / "rust/alloc-stdlib-0.2.4/LICENSE"
if (crates / "alloc-stdlib-0.2.4").is_dir() and not stdlib.exists():
    copy_license(crates / "alloc-no-stdlib-2.0.4/LICENSE", stdlib)

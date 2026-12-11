"""Runs INSIDE the built image (see `make smoke`).

Proves, on the real image OS/arch, that the Rust wheels (anydoc, pdf-inspector)
load, that the registry picks the fork parser, and that real sample files parse.
Exit code 0 = fine; any assertion failure = broken image.
"""

import os
import sys
from pathlib import Path

os.environ.setdefault("DJANGO_SETTINGS_MODULE", "paperless.settings")
os.environ["PAPERLESS_ANYDOC_ENABLED"] = "true"
os.environ["PAPERLESS_ANYDOC_GOTENBERG_ENDPOINT"] = ""  # no network in the smoke test
os.makedirs(os.environ.get("PAPERLESS_DATA_DIR", "/tmp/smoke-data"), exist_ok=True)

import django  # noqa: E402

django.setup()

from django.core.management import call_command  # noqa: E402

call_command("migrate", verbosity=0)  # parsers read ApplicationConfiguration

import anydoc  # noqa: E402, F401  (import check only)
import pdf_inspector  # noqa: E402, F401

from paperless.parsers import ParserContext  # noqa: E402
from paperless.parsers.anydoc import AnydocDocumentParser  # noqa: E402
from paperless.parsers.registry import get_parser_registry  # noqa: E402

SAMPLES = Path("/samples")  # mounted by `make smoke` (the image ships no test files)
CASES = [
    ("application/vnd.oasis.opendocument.text", SAMPLES / "tika/sample.odt"),
    (
        "application/vnd.openxmlformats-officedocument.wordprocessingml.document",
        SAMPLES / "tika/sample.docx",
    ),
    ("application/pdf", Path("/sample_files/simple-digital.pdf")),
]

failures = 0
for mime, path in CASES:
    cls = get_parser_registry().get_parser_for_file(mime, path.name, path)
    ok = cls is AnydocDocumentParser
    text = ""
    if ok:
        with cls() as parser:
            parser.configure(ParserContext())
            parser.parse(path, mime)
            text = parser.get_text().strip()
        ok = bool(text)
    print(f"{'OK  ' if ok else 'FAIL'} {path.name:24} parser={getattr(cls, '__name__', None)} chars={len(text)}")
    failures += not ok

sys.exit(1 if failures else 0)

"""Fixtures for the fork's anydoc parser tests.

Kept in this sub-package (instead of the shared ``parsers/conftest.py``) so that
no upstream file has to be patched for it. Sample-file fixtures such as
``sample_odt_file`` come from the parent conftest.
"""

from __future__ import annotations

from typing import TYPE_CHECKING

import pytest

from paperless.parsers.anydoc import AnydocDocumentParser

if TYPE_CHECKING:
    from collections.abc import Generator


@pytest.fixture()
def anydoc_parser() -> Generator[AnydocDocumentParser, None, None]:
    """Yield an AnydocDocumentParser and clean up its temporary directory afterwards."""
    with AnydocDocumentParser() as parser:
        yield parser

"""Guards for the fork's hooks into upstream files (see FORK.md).

The anydoc parser is wired into upstream through a few tiny patches (registry,
settings, docs, dependencies). If an upstream upgrade silently drops or breaks
one of them, these tests fail with a pointer to what to restore, even when every
other test is still green.
"""

from __future__ import annotations

import re
import tomllib
from pathlib import Path
from typing import TYPE_CHECKING

import pytest

from paperless.parsers.anydoc import AnydocDocumentParser
from paperless.parsers.registry import get_parser_registry
from paperless.parsers.registry import reset_parser_registry

if TYPE_CHECKING:
    from collections.abc import Generator

    from pytest_django.fixtures import SettingsWrapper

ODT_MIME = "application/vnd.oasis.opendocument.text"
# .../src/paperless/tests/parsers/anydoc/<this file> -> repository root
REPO_ROOT = Path(__file__).resolve().parents[5]
FORK_DEPENDENCIES = {"firecrawl-anydoc", "pdf-inspector"}


@pytest.fixture()
def fresh_registry() -> Generator[None, None, None]:
    """Build the registry from scratch so register_defaults() is exercised."""
    reset_parser_registry()
    yield
    reset_parser_registry()


@pytest.mark.usefixtures("fresh_registry")
class TestRegistryHook:
    """Patch: src/paperless/parsers/registry.py registers AnydocDocumentParser."""

    def test_selected_for_office_documents_when_enabled(
        self,
        settings: SettingsWrapper,
    ) -> None:
        settings.ANYDOC_ENABLED = True
        settings.ANYDOC_GOTENBERG_ENDPOINT = ""

        parser_class = get_parser_registry().get_parser_for_file(ODT_MIME, "a.odt")

        assert parser_class is AnydocDocumentParser, (
            "AnydocDocumentParser is not registered: restore the register_builtin() "
            "line in registry.py (overlay/patches/*registry.py.patch)"
        )

    def test_not_selected_when_disabled(self, settings: SettingsWrapper) -> None:
        settings.ANYDOC_ENABLED = False

        parser_class = get_parser_registry().get_parser_for_file(ODT_MIME, "a.odt")

        assert parser_class is not AnydocDocumentParser


class TestSettingsHook:
    """Patch: src/paperless/settings/__init__.py defines the ANYDOC_* settings."""

    def test_settings_exist_with_expected_types(
        self,
        settings: SettingsWrapper,
    ) -> None:
        assert isinstance(settings.ANYDOC_ENABLED, bool)
        assert isinstance(settings.ANYDOC_GOTENBERG_ENDPOINT, str)


class TestDocumentation:
    """Every PAPERLESS_ANYDOC_* variable read by settings is documented."""

    @staticmethod
    def _env_vars() -> set[str]:
        source = (REPO_ROOT / "src/paperless/settings/__init__.py").read_text()
        return set(re.findall(r"PAPERLESS_ANYDOC_[A-Z_]+", source))

    @pytest.mark.parametrize(
        "doc",
        ["docs/configuration.md", "paperless.conf.example"],
    )
    def test_env_vars_are_documented(self, doc: str) -> None:
        doc_path = REPO_ROOT / doc
        if not doc_path.exists():  # e.g. tests run from a trimmed tree
            pytest.skip(f"{doc} not available")
        env_vars = self._env_vars()
        assert env_vars, "no PAPERLESS_ANYDOC_* variable found in settings"
        text = doc_path.read_text()
        missing = sorted(v for v in env_vars if v not in text)
        assert not missing, f"{doc} does not document: {missing}"


class TestDependencies:
    """overlay/deps.txt was applied: the parser's libraries are declared."""

    def test_dependencies_declared_in_pyproject(self) -> None:
        pyproject = REPO_ROOT / "pyproject.toml"
        if not pyproject.exists():
            pytest.skip("pyproject.toml not available")
        declared = {
            re.split(r"[<>=!~ \[;]", dep, maxsplit=1)[0].lower().replace("_", "-")
            for dep in tomllib.loads(pyproject.read_text())["project"]["dependencies"]
        }
        assert declared >= FORK_DEPENDENCIES, (
            f"missing in pyproject.toml: {sorted(FORK_DEPENDENCIES - declared)}; "
            "run `make apply` (overlay/deps.txt)"
        )

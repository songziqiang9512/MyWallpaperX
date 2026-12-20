from __future__ import annotations

import os
import subprocess
import tempfile
from contextlib import contextmanager
from pathlib import Path
from unittest.mock import patch


@contextmanager
def isolated_git_fixture(prefix: str | None = None):
    # A caller may be inspecting another checkout or index; none of its
    # repository-specific environment should affect these local Git fixtures.
    local_git_vars = set(subprocess.check_output(
        ["git", "rev-parse", "--local-env-vars"], text=True,
        env={name: value for name, value in os.environ.items() if not name.startswith("GIT_")},
    ).splitlines()) | {"GIT_NAMESPACE"}
    fixture_env = {name: value for name, value in os.environ.items() if name not in local_git_vars}
    with patch.dict(os.environ, fixture_env, clear=True), tempfile.TemporaryDirectory(prefix=prefix) as folder:
        yield Path(folder)

"""Exercise the public deployment commands from outside the deploy checkout."""

import os
from pathlib import Path
import subprocess
import sys
import zipfile

import pytest


SCRIPTS = Path(__file__).resolve().parents[1] / "scripts"


def run(cwd, *args, **env):
    return subprocess.run(
        args,
        cwd=cwd,
        env={**os.environ, "MN_PUBLISH_PYTHON": sys.executable, **env},
        capture_output=True,
        text=True,
        timeout=20,
    )


@pytest.mark.parametrize(
    "script",
    ["release.sh", "publish/publish-component.sh", "release/client-artifacts.sh"],
)
def test_command_requires_an_explicit_action(script, tmp_path):
    entry = SCRIPTS / script
    help_result = run(tmp_path, entry, "--help")
    assert help_result.returncode == 0 and script in help_result.stdout
    default = run(tmp_path, entry)
    assert default.returncode == 0 and default.stdout == help_result.stdout
    assert run(tmp_path, entry, "../unknown", "--apply").returncode == 2
    assert not list(tmp_path.iterdir())


@pytest.mark.parametrize(
    ("script", "action", "option"),
    [
        ("release.sh", "all", "--resume-from"),
        ("release.sh", "all", "--publish-scripts"),
        ("release.sh", "changed", "--publish-scripts"),
        ("release.sh", "check-runtime", "--two-runtimes"),
        ("publish/publish-component.sh", "clients", "--from-tag"),
        ("publish/publish-component.sh", "core", "--core-dir"),
        ("publish/publish-component.sh", "membrane", "--skip-binary"),
        ("publish/publish-component.sh", "otterdesk", "--otterdesk-dir"),
        ("publish/publish-component.sh", "python", "--no-prune"),
        ("publish/publish-component.sh", "web-ui", "--web-ui-dir"),
        ("publish/publish-component.sh", "dmr", "--from-directory"),
        ("publish/publish-component.sh", "computer-use", "--skills-dir"),
    ],
)
def test_action_passes_options_to_its_own_handler(script, action, option, tmp_path):
    result = run(tmp_path, SCRIPTS / script, action, "--help")
    assert result.returncode == 0, result.stderr
    assert option in result.stdout


@pytest.mark.parametrize(
    ("args", "message"),
    [
        (["--plan", "--apply"], "mutually exclusive"),
        (["-v", "1.2.3", "--resume-from", "web-ui"], "add --apply"),
        (["--plan", "--publish-scripts"], "--publish-scripts requires --apply"),
        (
            ["--apply", "-v", "1.2.3", "--resume-from", "publish-scripts"],
            "--resume-from publish-scripts requires --publish-scripts",
        ),
    ],
)
def test_release_all_rejects_publishing_flags_without_apply(args, message, tmp_path):
    result = run(tmp_path, SCRIPTS / "release.sh", "all", *args)
    assert result.returncode == 1 and message in result.stderr
    assert not list(tmp_path.iterdir())


def test_release_all_help_documents_apply(tmp_path):
    result = run(tmp_path, SCRIPTS / "release.sh", "all", "--help")
    assert "[--plan | --apply]" in result.stdout
    for option in (
        "--version",
        "--auto",
        "--plan",
        "--apply",
        "--resume-from",
        "--publish-scripts",
    ):
        assert option in result.stdout
    assert "all --apply --publish-scripts" in result.stdout


def test_release_help_shows_commands_and_installer_publication(tmp_path):
    result = run(tmp_path, SCRIPTS / "release.sh", "--help")
    assert result.returncode == 0
    for command in ("all --plan", "all --apply", "changed --plan", "check-runtime"):
        assert command in result.stdout
    assert "changed --apply --publish-scripts" in result.stdout
    assert "all --apply --publish-scripts" in result.stdout
    assert not list(tmp_path.iterdir())


def test_membrane_podman_publisher_defaults_to_a_dry_run(tmp_path):
    result = run(tmp_path, SCRIPTS / "publish/membrane-podman.sh")
    assert result.returncode == 0, result.stderr
    assert "membrane-context-engine" in result.stdout
    assert "Dry run only" in result.stdout
    assert not list(tmp_path.iterdir())


def test_membrane_cross_build_matches_the_engine_image():
    source = SCRIPTS.parents[1] / "Membrane/Dockerfile"
    if not source.is_file():
        pytest.skip("requires the Membrane checkout")
    original = source.read_text()
    cross = (SCRIPTS / "release/membrane.Containerfile").read_text()
    stage = "# The engine is one static-TLS"
    assert cross[cross.index(stage) :] == original[original.index(stage) :]
    rust = next(line for line in original.splitlines() if "/rust:" in line)
    assert rust.split()[1] in cross
    for line in original.splitlines():
        if line.startswith("COPY membrane"):
            assert line in cross


def test_registry_setup_example_reaches_python_publisher():
    setup = (SCRIPTS / "setup_google_artifact_registry.sh").read_text()
    assert "./scripts/publish/publish-component.sh python --apply" in setup


def test_scripts_folder_contains_the_public_entry_points():
    entries = sorted(p.name for p in SCRIPTS.glob("*.sh") if p.is_file())
    assert entries == [
        "prepare_dev.sh",
        "release.sh",
        "save_install_support.sh",
        "setup_google_artifact_registry.sh",
    ]


def test_tag_writes_ci_outputs_after_validation(tmp_path):
    output = tmp_path / "output"
    envfile = tmp_path / "env"
    env = dict(
        GITHUB_OUTPUT=str(output),
        GITHUB_ENV=str(envfile),
        GITHUB_REF_NAME="v1.2.3-rc.1",
    )
    result = run(tmp_path, SCRIPTS / "release/client-artifacts.sh", "tag", **env)
    assert result.returncode == 0, result.stderr
    assert output.read_text().splitlines() == [
        "tag_name=v1.2.3-rc.1",
        "version=1.2.3-rc.1",
        "is_prerelease=true",
    ]
    assert envfile.read_text().splitlines() == [
        "TAG_NAME=v1.2.3-rc.1",
        "VERSION=1.2.3-rc.1",
        "IS_PRERELEASE=true",
    ]
    before = (output.read_bytes(), envfile.read_bytes())
    assert run(
        tmp_path, SCRIPTS / "release/client-artifacts.sh", "tag", "v01.2.3", **env
    ).returncode
    assert before == (output.read_bytes(), envfile.read_bytes())


def test_archive_and_check_work_together_in_another_checkout(tmp_path):
    repo = tmp_path / "sample"
    docs = repo / "docs"
    docs.mkdir(parents=True)
    (docs / "read me.txt").write_text("release")
    (repo / "dist").mkdir()
    (repo / "dist" / "old.txt").write_text("previous build")
    subprocess.run(["git", "init", "-q"], cwd=repo, check=True)
    subprocess.run(["git", "add", "-f", "docs", "dist"], cwd=repo, check=True)
    output = tmp_path / "output with spaces"
    command = [SCRIPTS / "release/client-artifacts.sh", "zip", "v1.2.3", output]
    result = run(docs, *command)
    assert result.returncode == 0, result.stderr
    archive = Path(result.stdout.strip())
    assert archive == output / "sample-v1.2.3.zip"
    with zipfile.ZipFile(archive) as z:
        assert z.namelist() == ["sample-v1.2.3/docs/read me.txt"]
    assert run(docs, *command).returncode
    check = [SCRIPTS / "release/client-artifacts.sh", "check"]
    assert run(docs, *check, archive).returncode == 0
    with zipfile.ZipFile(archive, "a") as z:
        z.writestr("node_modules/unwanted", "")
    assert run(docs, *check, archive).returncode
    archive.write_bytes(b"unreadable ZIP")
    assert run(docs, *check, archive).returncode
    assert run(docs, *check, tmp_path / "missing").returncode

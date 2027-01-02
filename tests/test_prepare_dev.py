"""Exercise SDK selection, verification and reuse without a network connection."""

import hashlib
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tarfile

import pytest

PREPARE = Path(__file__).resolve().parents[1] / "scripts/dev/prepare-dev-toolchain.sh"
PREPARE_HOST = PREPARE.parents[1] / "prepare_dev.sh"


@pytest.mark.parametrize(
    "system,machine,platform",
    [
        ("Linux", "aarch64", "arm64-linux"),
        ("Linux", "x86_64", "x86_64-linux"),
        ("Darwin", "arm64", "arm64-macos"),
        ("Darwin", "x86_64", "x86_64-macos"),
    ],
)
def test_prepare_verifies_then_reuses_the_host_sdk(tmp_path, system, machine, platform):
    name = f"wasi-sdk-34.0-{platform}"
    sdk_bin = tmp_path / name / "bin"
    tools = tmp_path / "tools"
    sdk_bin.mkdir(parents=True)
    tools.mkdir()
    programs = {
        sdk_bin / "clang": 'test "$1" = --target=wasm32-wasip2',
        sdk_bin / "llvm-ar": "exit 0",
        tools
        / "uname": 'if [ "$1" = -s ]; then echo "$SYSTEM"; else echo "$MACHINE"; fi',
        tools / "rustc": 'echo "$HOME/wasip2"',
        tools
        / "rustup": 'test "$*" = "target add wasm32-wasip2" && mkdir -p "$HOME/wasip2"',
        tools / "curl": '''while [ "$1" != -o ]; do shift; done
printf '%s\n' "$3" >> "$HOME/urls"
cp "$HOME/payload" "$2"''',
        tools / "wasm32-wasip2-clang": "exit 1",
    }
    for path, body in programs.items():
        path.write_text("#!/bin/sh\n" + body + "\n")
        path.chmod(0o755)

    payload = tmp_path / "payload"
    with tarfile.open(payload, "w:gz") as archive:
        archive.add(sdk_bin.parent, arcname=name)
    valid = payload.read_bytes()
    script = tmp_path / "prepare.sh"
    source = PREPARE.read_text().replace(
        "/opt/wasi-sdk", str(tmp_path / "opt/wasi-sdk")
    )
    script.write_text(
        re.sub(
            r"digest=[0-9a-f]{64}",
            "digest=" + hashlib.sha256(valid).hexdigest(),
            source,
        )
    )
    data = tmp_path / "user data"
    env = {
        "PATH": f"{tools}:/usr/bin:/bin",
        "HOME": str(tmp_path),
        "XDG_DATA_HOME": str(data),
        "SYSTEM": system,
        "MACHINE": machine,
    }

    def prepare(mode="--wasi-only", **overrides):
        return subprocess.run(
            ["bash", script, mode],
            env={**env, **overrides},
            capture_output=True,
            text=True,
            timeout=10,
        )

    payload.write_bytes(b"incomplete archive")
    probe = prepare("--wasi-path")
    assert probe.returncode and "wasm32-wasip2 target is missing" in probe.stderr
    assert not (tmp_path / "wasip2").exists()
    assert not data.exists()
    failed = prepare()
    assert failed.returncode and "checksum failed" in failed.stderr
    cache = data / "mirrorneuron/dev"
    assert list(cache.iterdir()) == []
    probe = prepare("--wasi-path")
    assert probe.returncode and "WASI SDK is missing" in probe.stderr
    assert len((tmp_path / "urls").read_text().splitlines()) == 1
    payload.write_bytes(valid)
    installed = prepare()
    assert installed.returncode == 0, installed.stderr
    assert Path(installed.stdout.strip()) == cache / name
    payload.unlink()
    cached = prepare()
    assert cached.returncode == 0, cached.stderr
    assert cached.stdout == installed.stdout
    probe = prepare("--wasi-path")
    assert probe.returncode == 0, probe.stderr
    assert probe.stdout == installed.stdout
    explicit = prepare(WASI_SDK_PATH=str(sdk_bin.parent))
    assert explicit.returncode == 0, explicit.stderr
    assert Path(explicit.stdout.strip()) == sdk_bin.parent
    url = f"https://github.com/WebAssembly/wasi-sdk/releases/download/wasi-sdk-34/{name}.tar.gz"
    assert (tmp_path / "urls").read_text().splitlines() == [url, url]


@pytest.mark.parametrize(
    "system,existing_node",
    [
        ("Linux", "missing"),
        ("Linux", "unsupported"),
        ("Linux", "missing-npm"),
        ("Darwin", "missing"),
    ],
)
def test_full_host_preparation_installs_missing_tools_and_reuses_them(
    tmp_path, system, existing_node
):
    scripts = tmp_path / "scripts"
    (scripts / "dev").mkdir(parents=True)
    script = scripts / PREPARE_HOST.name
    shutil.copyfile(PREPARE_HOST, script)
    installer = (PREPARE_HOST.parents[1] / "install.sh").read_text()
    wac_binary = b"#!/bin/sh\necho wac-cli 0.12.0\n"
    (tmp_path / "install.sh").write_text(
        re.sub(
            r"digest=[0-9a-f]{64}",
            "digest=" + hashlib.sha256(wac_binary).hexdigest(),
            installer,
        )
    )
    tools = tmp_path / "tools"
    tools.mkdir()
    fixtures = tmp_path / "fixtures"
    fixtures.mkdir()

    def executable(path, lines):
        path.write_text("#!/bin/sh\n" + lines + "\n")
        path.chmod(0o755)

    # Keep the test independent of installed tool versions or package managers.
    for name in (
        "bash",
        "sh",
        "awk",
        "grep",
        "dirname",
        "basename",
        "mkdir",
        "mktemp",
        "cp",
        "ln",
        "mv",
        "rm",
        "tar",
        "gzip",
        "chmod",
    ):
        (tools / name).symlink_to(shutil.which(name))
    if checksum := shutil.which("sha256sum"):
        (tools / "sha256sum").symlink_to(checksum)
    else:
        (tools / "sha256sum").write_text(
            f"#!{sys.executable}\nimport hashlib, sys\nprint(hashlib.sha256(open(sys.argv[1], 'rb').read() if len(sys.argv)>1 else sys.stdin.buffer.read()).hexdigest())\n"
        )
        (tools / "sha256sum").chmod(0o755)
    machine = "arm64" if system == "Darwin" else "aarch64"
    executable(
        tools / "uname",
        f'if [ "$1" = -s ]; then echo {system}; else echo {machine}; fi',
    )
    executable(tools / "id", "echo 0")
    executable(tools / "git", "exit 0")
    if existing_node == "unsupported":
        executable(tools / "node", "exit 1")
    elif existing_node == "missing-npm":
        executable(tools / "node", "exit 0")
    executable(
        tools / "apt-get",
        """echo "apt-get $*" >> "$HOME/calls"
if [ "$1" = install ]; then
  for tool in cc c++ make cmake pkg-config protoc; do cp "$HOME/fixtures/ok" "$HOME/tools/$tool"; done
fi""",
    )
    executable(fixtures / "ok", "exit 0")
    if system == "Darwin":
        for tool in ("cc", "c++", "make", "cmake", "pkg-config", "xcode-select"):
            executable(tools / tool, "exit 0")
        executable(
            tools / "brew",
            '''if [ "$*" = "--prefix openjdk" ]; then echo "$HOME/openjdk"; exit; fi
echo "brew $*" >> "$HOME/calls"
test "$*" = "install --formula protobuf elixir openjdk" || exit 1
mkdir -p "$HOME/openjdk/bin"
cp "$HOME/fixtures/java" "$HOME/openjdk/bin/java"
cp "$HOME/fixtures/ok" "$HOME/tools/protoc"
cp "$HOME/fixtures/ok" "$HOME/tools/elixir"
cp "$HOME/fixtures/mix" "$HOME/tools/mix"''',
        )
        # macOS ships a stub, and Homebrew leaves its JDK off PATH.
        executable(tools / "java", "echo Unable to locate a Java Runtime. >&2; exit 1")
        executable(fixtures / "java", "echo 'openjdk version \"25.0.1\"' >&2")
        executable(
            fixtures / "mix",
            """case "$*" in
  "local.hex --force --if-missing"|"local.rebar --force --if-missing")
    if [ ! -f "$HOME/$1" ]; then
      echo "mix $*" >> "$HOME/calls"
      : > "$HOME/$1"
    fi;;
  *) exit 1;;
esac""",
        )
    # The minimal Rust profile has neither rustfmt nor Clippy.
    executable(
        fixtures / "rustup",
        """if [ "$*" = "component list --installed" ]; then
  if [ -f "$HOME/llvm-tools" ]; then echo llvm-tools-aarch64; fi
  exit 0
fi
echo "rustup $*" >> "$HOME/calls"
case "$*" in
  "component add rustfmt clippy") : > "$HOME/rust-components";;
  "component add llvm-tools") : > "$HOME/llvm-tools";;
  *) exit 1;;
esac""",
    )
    executable(fixtures / "rustc", "echo rustc 1.100.0")
    executable(
        fixtures / "cargo",
        """case "$1" in
  fmt|clippy) test -f "$HOME/rust-components" || exit 1;;
  llvm-cov) test -f "$HOME/llvm-cov" || exit 1;;
  install) echo "cargo $*" >> "$HOME/calls"; : > "$HOME/llvm-cov";;
esac
echo cargo 1.100.0""",
    )
    executable(
        fixtures / "rustup.sh",
        """mkdir -p "$CARGO_HOME/bin"
for tool in rustup rustc cargo; do cp "$HOME/fixtures/$tool" "$CARGO_HOME/bin/$tool"; done""",
    )
    executable(fixtures / "python3.12", "echo 3.12")
    executable(
        fixtures / "uv",
        """if [ "$1" = python ]; then
  cp "$HOME/fixtures/python3.12" "$UV_PYTHON_BIN_DIR/python3.12"
else echo uv 1.0; fi""",
    )
    executable(fixtures / "uv.sh", 'cp "$HOME/fixtures/uv" "$UV_UNMANAGED_INSTALL/uv"')
    executable(
        tools / "curl",
        '''while [ "$1" != -o ]; do
  case "$1" in https://*) url=$1;; esac
  shift
done
case "$3" in */wac-cli-aarch64-*) url=$3;; esac
echo "$url" >> "$HOME/calls"
case "$url" in
  https://sh.rustup.rs) file=rustup.sh;;
  https://astral.sh/uv/install.sh) file=uv.sh;;
  */wac-cli-aarch64-*) file=wac;;
  */SHASUMS256.txt) file=node-shasums.txt;;
  */node-v24.24.0-linux-arm64.tar.gz|*/node-v24.24.0-darwin-arm64.tar.gz) file=node.tar.gz;;
  *) exit 1;;
esac
cp "$HOME/fixtures/$file" "$2"''',
    )
    executable(
        scripts / "dev" / PREPARE.name,
        'echo WASI >> "$HOME/calls"; echo /cached/wasi-sdk',
    )
    name = f"node-v24.24.0-{system.lower()}-arm64"
    node_bin = fixtures / name / "bin"
    node_bin.mkdir(parents=True)
    executable(node_bin / "node", 'if [ "$1" = --version ]; then echo v24.24.0; fi')
    executable(node_bin / "npm", "echo 11.0.0")
    executable(node_bin / "npx", "echo 11.0.0")
    archive = fixtures / "node.tar.gz"
    with tarfile.open(archive, "w:gz") as payload:
        payload.add(node_bin.parent, arcname=name)
    valid = archive.read_bytes()
    (fixtures / "node-shasums.txt").write_text(
        f"{hashlib.sha256(valid).hexdigest()}  {name}.tar.gz\n"
    )
    env = {
        "HOME": str(tmp_path),
        "PATH": str(tools),
        "CARGO_HOME": str(tmp_path / "cargo"),
        "XDG_DATA_HOME": str(tmp_path / "data"),
    }

    def prepare():
        return subprocess.run(
            [str(tools / "bash"), str(script)],
            env=env,
            capture_output=True,
            text=True,
            timeout=15,
        )

    archive.write_bytes(b"incomplete download")
    result = prepare()
    assert result.returncode and "Node.js archive checksum failed" in result.stderr
    assert "WASI" not in (tmp_path / "calls").read_text()
    node = tmp_path / "data/mirrorneuron/dev/node24/bin/node"
    assert not node.exists()

    archive.write_bytes(valid)
    (fixtures / "wac").write_bytes(b"corrupt")
    result = prepare()
    assert (
        result.returncode
        and "WAC v0.12.0 checksum verification failed" in result.stderr
    )
    assert not (tmp_path / ".local/bin/wac").exists()
    (fixtures / "wac").write_bytes(wac_binary)
    result = prepare()
    assert result.returncode == 0, result.stdout + result.stderr
    assert "Developer host is ready" in result.stdout
    assert "For Node.js and npm in this shell, run: export PATH=" in result.stdout
    assert node.is_file()
    assert (tmp_path / "cargo/bin/cargo").exists()
    user_bin = tmp_path / ".local/bin"
    assert (user_bin / "python3.12").exists()
    assert (user_bin / "wac").read_bytes() == wac_binary
    assert "For WAC in this shell" in result.stdout
    (fixtures / "wac").unlink()
    for tool, version in (
        ("node", "v24.24.0"),
        ("nodejs", "v24.24.0"),
        ("npm", "11.0.0"),
        ("npx", "11.0.0"),
    ):
        command = subprocess.run(
            [tool, "--version"],
            env={**env, "PATH": f"{user_bin}:{tools}"},
            capture_output=True,
            text=True,
            timeout=5,
            check=True,
        )
        assert command.stdout.strip() == version
    calls = (tmp_path / "calls").read_text().splitlines()
    if system == "Darwin":
        assert (tools / "elixir").is_file()
        assert calls.count("brew install --formula protobuf elixir openjdk") == 1
        assert calls.count("mix local.hex --force --if-missing") == 1
        assert calls.count("mix local.rebar --force --if-missing") == 1
    else:
        assert any(
            call.startswith("apt-get install")
            and "build-essential" in call
            and "protobuf-compiler" in call
            for call in calls
        )
    assert calls.count("https://sh.rustup.rs") == 1
    assert calls.count("rustup component add rustfmt clippy") == 1
    assert calls.count("rustup component add llvm-tools") == 1
    assert calls.count("cargo install cargo-llvm-cov --version 0.9.2 --locked") == 1
    assert calls.count("https://astral.sh/uv/install.sh") == 1

    # Hosts prepared by earlier versions only have the cached Node distribution.
    (user_bin / "npm").unlink()
    (user_bin / "npx").unlink()
    executable(user_bin / "npx", "echo existing tool")
    result = prepare()
    assert result.returncode == 0, result.stdout + result.stderr
    assert (tmp_path / "calls").read_text().splitlines() == [*calls, "WASI"]
    assert (user_bin / "npm").resolve() == node.parent / "npm"
    assert (user_bin / "npx").read_text() == "#!/bin/sh\necho existing tool\n"

"""Reset and uninstall remove only their own workers, gateway and microservices."""

import os
import subprocess
import sys
from pathlib import Path

import pytest

DEPLOY = Path(__file__).resolve().parents[1]
PODMAN = f"""#!{sys.executable}
import os, sys
args = sys.argv[1:]
if args[0] == "ps" and "label=mirror-neuron.resource-kind=microservice" in args:
    print("web" if f"label=mirror-neuron.home={{os.environ['ROOT']}}/own" in args else "")
elif args[0] == "ps":
    for name, home in (("a", "own"), ("b", "own"), ("c", "other")):
        root = os.environ["ROOT"]
        print(name, f"id-{{home}}", f"{{root}}/{{home}}/openshell-state/0.1.12/bin/openshell-sandbox")
elif args[:2] == ["container", "inspect"]:
    owner = os.environ["GATEWAY_OWNER"]
    if not owner:
        sys.exit(125)
    print("/run/podman/podman.sock")
    print(f"{{os.environ['ROOT']}}/{{owner}}/openshell-state/0.1.12")
elif args[0] == os.environ["FAIL"]:
    sys.exit(1)
else:
    print(*args, file=open(os.environ["ROOT"] + "/calls", "a"))
"""


@pytest.mark.parametrize(
    "script,name",
    [
        ("install.sh", "mn_remove_sandbox_containers"),
        ("uninstall.sh", "remove_sandbox_containers"),
    ],
)
@pytest.mark.parametrize("gateway", ["own", "other", ""])
@pytest.mark.parametrize("fail", ["none", "rm"])
def test_removes_only_its_own_workers(tmp_path, script, name, gateway, fail):
    (tmp_path / "own").mkdir()
    (tmp_path / "other").mkdir()
    # The state path in the labels and MN_HOME can name the same directory.
    (tmp_path / "link").symlink_to(tmp_path / "own")
    podman = tmp_path / "podman"
    podman.write_text(PODMAN)
    podman.chmod(0o755)
    source = (DEPLOY / script).read_text()
    start = source.index(f"function {name}()")
    function = source[start : source.index("\n}\n", start) + 3]
    result = subprocess.run(
        ["bash", "-euc", f'{function}\n{name} "$ROOT/link"'],
        env={
            "PATH": f"{tmp_path}{os.pathsep}/usr/bin{os.pathsep}/bin",
            "ROOT": str(tmp_path),
            "GATEWAY_OWNER": gateway,
            "FAIL": fail,
        },
        capture_output=True,
        text=True,
    )
    calls = tmp_path / "calls"
    lines = calls.read_text().splitlines() if calls.exists() else []
    if fail == "rm":
        assert result.returncode and not lines
        return
    assert result.returncode == 0, result.stderr
    removed = [line.split()[-1] for line in lines if line.startswith("rm ")]
    assert removed == ["web", "a", "b"] + ["mirror-neuron-openshell"] * (
        gateway == "own"
    )
    assert any(line.startswith("volume rm") and "id-own" in line for line in lines)
    assert not any("id-other" in line for line in lines)

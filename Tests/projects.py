"""End-to-end checks using the disposable Keychain service, without network or UI."""
from pathlib import Path
from base64 import b64decode
import json
import os
import shutil
import subprocess
import sys
import tempfile

tool = str(Path(sys.argv[1]).absolute())
if "KEYDISH_TEST_ID" not in os.environ or Path(tool).name != "fixture":
    sys.exit("Use ./Tests/test.sh.")
checks = 0
test_input = b"synthetic-imported-value"
message = b"\x00\xffoffline-signature-test\n"

def execute(*args, work=None, status=0, data=b""):
    global checks
    result = subprocess.run([tool, *args], cwd=work, input=data, capture_output=True, timeout=20)
    assert result.returncode == status, (args[0], result.returncode, status, result.stderr[:120])
    assert test_input not in result.stdout + result.stderr
    if status == 0: assert not result.stderr
    checks += 1
    return result.stdout

def cli(*args, **kw):
    return execute("--no-prompt", *args, **kw)

def fixture(*args, **kw):
    return execute("fixture", *args, **kw)

def setting(value):
    fixture("settings", value)

with tempfile.TemporaryDirectory() as folder:
    base = Path(folder)
    first = base / "red" / "project"
    second = base / "blue" / "project"
    nested = first / "src"
    nested.mkdir(parents=True)
    (first / ".git").mkdir()
    second.mkdir(parents=True)
    (second / ".git").write_text("gitdir: unused")
    (first / "alias").symlink_to(second, target_is_directory=True)
    os.chdir(first)
    setting("defaults")
    assert b"Trusted command" in cli("doctor")
    assert b"Ask every time" in cli("--global", "doctor")
    assert cli("generate", "session") == b"Generated session.\n"
    fixture("inspect-guarded", "session")
    cli("generate", "session", status=3)
    cli("generate", "bad name", status=1)
    cli("generate", "bad", "--stdin", status=1)
    cli("generate", "bad", "--access", "once", status=5)
    cli("generate", "ask", "--access", "ask")
    assert b"Ask every time" in cli("permissions", "ask")
    cli("has", "session", work=nested)
    cli("has", "session", work=first / "alias", status=4)
    cli("has", "session", work=second, status=4)
    cli("permissions", "session", work=second, status=4)
    cli("replace", "session", "--stdin", data=test_input, work=second, status=4)
    cli("remove", "session", "--confirm", work=second, status=4)
    assert cli("list", work=second) == b""
    cli("--global", "has", "session", status=4)
    cli("--global", "generate", "session")
    cli("--global", "has", "session", work=second)
    cli("has", "session", work=second, status=4)
    cli("add", "session", "--stdin", data=test_input, work=second)
    assert cli("list", work=second) == b"session\tsecret\n"
    (nested / ".git").mkdir()
    cli("has", "session", work=nested, status=4)
    (nested / ".git").rmdir()
    cli("generate", "plain", work=base)
    cli("has", "plain", work=first, status=4)
    cli("has", "plain", work=base)
    second.rename(base / "other")
    second.mkdir()
    (second / ".git").mkdir()
    cli("has", "session", work=second, status=4)

    # Every part of a remembered invocation matters. Preview never launches it.
    program = first / "local-tool"
    shutil.copy("/usr/bin/true", program)
    args = ["--stdin", "session", "--", str(program), "synthetic-argument"]
    cli("check", *args, status=6)
    cli("run", *args, status=6)
    fixture("remember", "session", *args)
    cli("check", *args)
    before_launch = json.loads(fixture("activity"))
    cli("check", *args)
    assert json.loads(fixture("activity")) == before_launch
    cli("run", *args)
    launched = json.loads(fixture("activity"))[0]
    assert launched["automatic"] and launched["entryID"]
    assert launched["action"] == "Run" and launched["result"] == "Launched"
    assert any(e.get("entryID") == launched["entryID"] and e["action"] == "Generate" for e in before_launch)
    # Launch from another live parent. The original Python process remains alive.
    another = subprocess.run([sys.executable, "-c",
        "import subprocess, sys; sys.exit(subprocess.run(sys.argv[1:]).returncode)",
        tool, "--no-prompt", "run", *args], capture_output=True, timeout=20)
    assert another.returncode == 6
    assert b"Same parent process: yes" in cli("permissions", "session")
    fixture("forget", "session")
    assert b"Needs approval" in cli("permissions", "session")
    cli("check", *args, status=6)
    cli("run", *args, status=6)
    fixture("inspect-guarded", "session")
    fixture("remember", "session", *args)
    cli("check", *args)
    setting("paused")
    cli("check", *args, status=5)
    setting("defaults")
    cli("check", *args, status=6)
    fixture("expired-command", "session", *args)
    cli("check", *args, status=6)
    cli("run", *args, status=6)
    assert b"Approval ended" in cli("permissions", "session")
    fixture("remember", "session", *args)
    cli("check", *args)
    cli("run", *args, work=nested, status=6)
    cli("run", *args, work=second, status=4)
    cli("--global", "run", *args, status=6)
    cli("run", *args[:-1], "changed", status=6)
    cli("run", "--env", "DATA=session", *args[2:], status=6)
    cli("run", "--stdin", "session", "--", "/usr/bin/true", "synthetic-argument", status=6)
    shutil.copy("/usr/bin/false", program)
    cli("run", *args, status=6)
    assert b"One command remembered" in cli("permissions", "session")
    cli("remove", "session", "--confirm", status=6)
    cli("replace", "session", "--stdin", data=test_input, status=6)
    fixture("inspect-random", "session")
    setting("no-generate")
    cli("generate", "blocked", status=5)
    cli("add", "imported", "--stdin", data=test_input)
    setting("ask-generate")
    cli("generate", "blocked", status=6)
    setting("defaults")
    setting("no-create")
    cli("add", "blocked", "--stdin", data=test_input, status=5)
    cli("generate", "signer", "--signing")
    cli("generate", "signer", "--signing", status=3)
    assert b"Sign only" in cli("permissions", "signer")
    pub = b64decode(cli("public-key", "signer").strip(), validate=True)
    assert len(pub) == 32
    cli("public-key", "session", status=5)
    cli("sign", "session", "--stdin", data=message, status=5)
    cli("sign", "signer", "--stdin", data=message, status=6)
    cli("sign", "signer", "--stdin", data=message, work=second, status=4)
    cli("replace", "signer", "--stdin", data=test_input, status=5)
    fixture("inspect-guarded", "signer")
    fixture("sign-policy", "signer", "once")
    pub = b64decode(cli("public-key", "signer").strip(), validate=True)
    cli("run", "--stdin", "signer", "--", "/usr/bin/true", status=5)
    cli("run", "--env", "KEY=signer", "--", "/usr/bin/true", status=5)
    cli("check", "--user", "USER=signer", "--", "/usr/bin/true", status=5)
    assert b"Review signing access" in cli("permissions", "signer")
    cli("sign", "signer", "--stdin", data=message, status=5)
    assert b64decode(cli("public-key", "signer").strip(), validate=True) == pub
    fixture("sign-policy", "signer", "blocked")
    cli("public-key", "signer", status=4)
    fixture("sign-policy", "signer", "always")
    setting("paused")
    cli("generate", "paused", status=5)
    cli("sign", "signer", "--stdin", data=message, status=5)
    cli("public-key", "signer", status=5)
    setting("defaults")
    history = fixture("activity")
    assert b"synthetic-argument" not in history and b"offline-signature-test" not in history
    events = json.loads(history)
    assert 0 < len(events) <= 50
    public_fields = {"action","date","id","name","program","project","result"}
    assert all(public_fields <= set(e) <= public_fields | {"entryID", "automatic"} for e in events)
    assert all("automatic" not in e or (e["action"] == "Run" and e["result"] == "Launched") for e in events)
    assert {"Allowed", "Launched", "Blocked", "Needs approval"} <= {e["result"] for e in events}
    assert any(e["action"] == "Sign" and e["result"] == "Needs approval" for e in events)
    assert not any(e["action"] == "Sign" and e["result"] == "Allowed" for e in events)
    assert any(e["action"] == "Run" and e["result"] == "Launched" and e["program"] == "local-tool" for e in events)
print(f"{checks} project, generation, command approval, signing and activity checks passed.")

"""Use the disposable client only. Never print a credential, child output or caller environment."""
import concurrent.futures
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import uuid

tool = Path(sys.argv[1]).absolute()
if tool.name != "fixture" or str(uuid.UUID(os.environ["KEYDISH_TEST_ID"])).upper() != os.environ["KEYDISH_TEST_ID"]:
    sys.exit("Use ./Tests/test.sh")

def call(*args, data=b"", expected=0):
    result = subprocess.run([tool, *args], input=data, capture_output=True, timeout=20)
    assert result.returncode == expected, (args[0], result.returncode, expected)
    return result.stdout

def cli(*args, **options):
    return call("--no-prompt", *args, **options)

def setup(*args):
    return call("fixture", *args)

def invocation(name):
    return ["--env", "VALUE="+name, "--", sys.executable, "-c",
            "import os,sys; assert os.environ.get('VALUE'); assert 'KEYDISH_CALLER' not in os.environ; assert not sys.stdin.buffer.read()"]

os.environ["KEYDISH_CALLER"] = "unrelated-test-marker"
setup("settings", "unattended")
for name, opts in [("one-run", ["--access", "once"]), ("limited", ["--access", "5m"]), ("auto", [])]:
    cli("generate", name, *opts)
    cli("run", *invocation(name), data=b"unrelated input")
    if name == "one-run":
        cli("run", *invocation(name), expected=5)
        setup("inspect-guarded", name)

# Give the parent an open descriptor. It must not reach the recipient.
with tempfile.TemporaryFile() as marker:
    fd = marker.fileno()
    check = f"""import os
try:
    stat = os.fstat({fd})
except OSError:
    pass
else:
    assert stat.st_ino != {os.fstat(fd).st_ino}
"""
    result = subprocess.run([tool, "--no-prompt", "run", "--stdin", "auto", "--", sys.executable, "-c", check],
                            pass_fds=(fd,), capture_output=True, timeout=20)
    assert result.returncode == 0
cli("run", "--stdin", "auto", "--", sys.executable, "-c", "import os,signal; os.kill(os.getpid(), signal.SIGTERM)", expected=143)
with tempfile.TemporaryDirectory() as folder:
    invalid = Path(folder) / "invalid"
    invalid.write_bytes(b"")
    invalid.chmod(0o700)
    cli("generate", "failed-launch", "--access", "once")
    cli("run", "--stdin", "failed-launch", "--", invalid, expected=126)
    cli("check", "--stdin", "failed-launch", "--", "/usr/bin/true", expected=5)
    setup("inspect-guarded", "failed-launch")
print("Unrelated descriptors closed. Signals and failed launches preserved their status.")

# Canonically identical text can have different UTF-8 bytes on both output streams.
cli("add", "composed", "--stdin", data="café".encode())
cli("add", "decomposed", "--stdin", data="cafe\u0301".encode())
emit = """import os, sys, time
a, b = os.environb[b'VALUE'], sys.stdin.buffer.read()
assert a != b and len(a) == 5 and len(b) == 6
for fd in (1, 2):
    os.write(fd, a[:2])
    time.sleep(.03)
    os.write(fd, a[2:] + b' ' + b[:3])
    time.sleep(.03)
    os.write(fd, b[3:])
"""
result = subprocess.run([tool, "--no-prompt", "run", "--env", "VALUE=composed", "--stdin",
                         "decomposed", "--", sys.executable, "-c", emit], capture_output=True, timeout=20)
assert result.returncode == 0 and result.stdout == result.stderr == b"[REDACTED] [REDACTED]"
print("Both UTF-8 forms were masked on standard output and error.")

setup("settings", "rotate")
cli("generate", "rotation")
args = invocation("rotation")
setup("remember", "rotation", *args)
cli("run", *args, data=b"unrelated input")
cli("replace", "rotation", "--stdin", data=b"test-only-replacement")
assert b"No command remembered" in cli("permissions", "rotation")
cli("check", *args, expected=6)
cli("run", *args, expected=6)
setup("inspect-guarded", "rotation")
with tempfile.TemporaryDirectory() as folder:
    user = Path(folder) / "sample"
    user.write_text("prior")
    cli("add", "login", "--stdin", "--user-file", user, data=b"sample")
    login = ["--user", "ACCOUNT=login", "--", "/usr/bin/true"]
    setup("remember", "login", *login)
    cli("check", *login)
    user.write_text("changed")
    cli("replace", "login", "--stdin", "--user-file", user, data=b"sample")
    cli("check", *login, expected=6)
    setup("inspect-guarded", "login")
print("All unattended modes isolate inputs. Changing a value or username forgets the command.")

cli("generate", "private-entry", "--access", "blocked")
setup("inspect-guarded", "private-entry")
cli("has", "private-entry", expected=4)
cli("generate", "sign-once", "--signing")
setup("inspect-guarded", "sign-once")
public = cli("public-key", "sign-once")
cli("sign", "sign-once", "--stdin", data=b"A"*(1024*1024+1), expected=1)
cli("sign", "sign-once", "--stdin", data=b"A"*(1024*1024), expected=6)

def sign(_):
    result = subprocess.run([tool, "--no-prompt", "sign", "sign-once", "--stdin"],
                            capture_output=True, input=b"test", timeout=45)
    reason = result.stderr.decode(errors="replace").strip()
    return (result.returncode, reason if reason.startswith("keydish: ") else "")

with concurrent.futures.ThreadPoolExecutor(8) as pool:
    outcomes = list(pool.map(sign, range(8)))
codes = [code for code, _ in outcomes]
assert codes == [6] * 8, outcomes
assert cli("public-key", "sign-once") == public
for legacy in ["once", "timed", "always"]:
    setup("sign-policy", "sign-once", legacy)
    cli("sign", "sign-once", "--stdin", data=b"test", expected=5)
print("Guarded reads refused. Signing limits held. Eight simultaneous requests required approval. Legacy silent signing blocked.")

setup("missing-settings")
for attempt in (["list"], ["generate","later"], ["public-key","sign-once"], ["run",*args]):
    cli(*attempt, expected=5)
setup("recover")
assert b"paused" in cli("doctor")
cli("list", expected=5)
setup("settings", "defaults")
cli("has", "rotation")
cli("run", *args, expected=6)
setup("malformed-settings")
cli("list", expected=5)
setup("recover")
assert b"paused" in cli("doctor")
cli("list", expected=5)
setup("settings", "defaults")
cli("check", *args, expected=6)
print("Missing or malformed policy blocked access. Paused recovery preserved the entries.")

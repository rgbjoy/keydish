"""Use unique disposable items and verify the isolated CLI across process boundaries."""
from pathlib import Path
from subprocess import run, PIPE
import sys, os, secrets, tempfile, hashlib
if "KEYDISH_TEST_ID" not in os.environ or Path(sys.argv[1]).name != "fixture":
    sys.exit("Run ./Tests/test.sh to use an isolated test service.")
tool = str(Path(sys.argv[1]).expanduser().absolute())
prefix = "keydish-test-" + secrets.token_hex(10)
name, second, absent = prefix, prefix + "-key", prefix + "-absent"
first = ("  p%ss'\"d:🍎-$x\\a" + secrets.token_hex() + "  ").encode()
next_value = b"second-" + secrets.token_hex().encode()
username = (prefix + "@example.test").encode()
key = b"-----BEGIN TEST-----\n" + secrets.token_hex(650).encode() + b"\n-----END TEST-----\n"
tracked = []
checks = 0

def perform(*args, data=b"", status=0, expected=None, stderr=None):
    global checks
    result = run([tool, *args], input=data, stdout=PIPE, stderr=PIPE, timeout=15)
    assert result.returncode == status, (args[0], result.returncode, status, result.stderr[:160] if b"keydish: " in result.stderr else b"")
    for actual in [result.stdout, result.stderr]:
        for private in [first, next_value, username, key]:
            assert private not in actual, "Unmasked output"
    if expected is not None: assert result.stdout == expected, (args[0], "unexpected stdout length", len(result.stdout), len(expected))
    if stderr is not None: assert result.stderr == stderr, (args[0], "unexpected stderr")
    checks += 1
    return result

try:
    perform("doctor")
    perform("has", name, status=4)
    perform("show", name, status=2)
    perform("get", name, status=2)
    perform("add", name, "raw-argument-is-not-accepted", status=1)
    perform("add", "bad name", "--stdin", data=b"test", status=1)
    perform("add", absent, "--stdin", data=b"", status=1)
    perform("add", absent, "--stdin", data=b"A\x00B", status=1)
    perform("add", absent, "--stdin", data=b"\xff", status=1)
    perform("add", absent, "--stdin", data=b"x"*12289, status=1)
    perform("replace", absent, "--stdin", data=b"nothing", status=4)
    perform("has", absent, status=4)
    with tempfile.TemporaryDirectory() as folder:
        path = Path(folder) / "synthetic-username"
        path.write_bytes(username)
        perform("add", name, "--stdin", "--user-file", str(path), data=first)
        tracked.append(name)
    perform("has", name, expected=b"present\n")
    perform("add", name, "--stdin", data=next_value, status=3)
    perform("add", second, "--stdin", data=key)
    tracked.append(second)
    listing = perform("list").stdout
    assert name.encode()+b"\tlogin\n" in listing and second.encode()+b"\tsecret\n" in listing
    perform("run","--user","KEYDISH_USER="+second, "--", "/usr/bin/true",status=1)
    perform("run","--env","KEYDISH_PASS="+absent, "--", "/usr/bin/true",status=4)
    perform("run","--env","KEYDISH_PASS="+name, "--env","KEYDISH_PASS="+second,"--","/usr/bin/true",status=1)
    perform("run","--env","1INVALID="+name, "--", "true",status=1)
    perform("run","--stdin",name, "--", "not-a-real-command-" + prefix,status=127)
    perform("run","--stdin",name,"--","/bin/cat",expected=b"[REDACTED]")
    perform("run","--env","KEYDISH_PASS="+name,"--","printenv","KEYDISH_PASS",expected=b"[REDACTED]\n")
    perform("run","--stdin",second, "--","/bin/cat",expected=b"[REDACTED]")
    # Pass known synthetic input through the test subprocess's stdin for a byte-exact comparison.
    expected_digest = hashlib.sha256(b"\0".join([first, username, key])).hexdigest()
    program = (
        "import os,sys,time,hashlib\n"
        "s=os.environb[b'KEYDISH_PASS']; u=os.environb[b'KEYDISH_USER']; k=sys.stdin.buffer.read()\n"
        f"assert hashlib.sha256(s+b'\\0'+u+b'\\0'+k).hexdigest() == '{expected_digest}'\n"
        "assert 'KEYDISH_CHECK' not in os.environ and 'KEYDISH_KEY' not in os.environ\n"
        "os.write(1,b'a'*65537+s[:5]);time.sleep(.04);os.write(1,s[5:]+b' '+u+b' '+k+b' done')\n"
        "os.write(2,b'warn: '+s[:7]);time.sleep(.04);os.write(2,s[7:]+b'!\\n');sys.exit(17)\n"
    )
    os.environ["KEYDISH_CHECK"] = os.environ["KEYDISH_KEY"] = "public-test-marker"
    perform("run","--user","KEYDISH_USER="+name,"--env","KEYDISH_PASS="+name,"--stdin",second,"--",sys.executable,"-c",program,
            status=17, expected=b"a"*65537+b"[REDACTED] [REDACTED] [REDACTED] done",stderr=b"warn: [REDACTED]!\n")
    del os.environ['KEYDISH_CHECK'], os.environ['KEYDISH_KEY']
    perform("replace", name, "--stdin", data=next_value)
    perform("run","--env","KEYDISH_PASS="+name,"--user","KEYDISH_USER="+name,"--", sys.executable,"-c","import os;print(os.environ['KEYDISH_PASS']);print(os.environ['KEYDISH_USER'])",
            expected=b"[REDACTED]\n[REDACTED]\n")
    perform("run","--stdin",name,"--",sys.executable,"-c","import sys;assert sys.stdin.buffer.read().startswith(b'second-')")
    perform("remove",name,status=2)
    perform("has",name)
finally:
    for test in tracked:
        perform("remove",test,"--confirm")
        perform("has",test,status=4)
print(f"{checks} CLI checks passed. Disposable items removed.")

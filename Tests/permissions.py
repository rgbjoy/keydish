"""Exercise real Keychain persistence with an isolated test service and no password prompts."""
import concurrent.futures
import os, shutil, subprocess, sys, tempfile
from pathlib import Path

tool = str(Path(sys.argv[1]).absolute())
if "KEYDISH_TEST_ID" not in os.environ or Path(tool).name != "fixture":
    sys.exit("Run ./Tests/test.sh to use an isolated test service.")
checks = 0
def call(*args, status=0, work=None, data=b""):
    global checks
    result = subprocess.run([tool,*args], input=data, capture_output=True, cwd=work, timeout=10)
    assert result.returncode == status, (args, result.returncode, result.stderr)
    assert b"temporary-test-value" not in result.stdout + result.stderr
    checks += 1
    return result.stdout

def cli(*args, **opts): return call("--no-prompt", *args, **opts)
def seed(name,*args): call("fixture","seed",name,*args)
def setting(name): call("fixture","settings",name)
def use(name,status=0,mode="run",path="/usr/bin/true",work=None):
    return cli(mode, "--stdin",name,"--",path,status=status,work=work)
def edit(name,status): cli("replace", name, "--stdin", data=b"replacement",status=status)
def delete(name,status): cli("remove", name, "--confirm",status=status)
def bind(option,name,status):
    cli("run",option,"VAR="+name,"--","/usr/bin/true",status=status)
for name in ["expired","one","touch","mac","private","unlisted","stdin","environment","useronly","nouser"]:
    seed(name)
listing=cli("list")
assert b"private" not in listing and b"unlisted" not in listing and b"stdin" in listing
for action in ("has","permissions"): cli(action,"private",status=4)
use("private",4)
edit("private",4)
delete("private",4)
use("unlisted")
use("expired",5)
use("expired",5,"check")
for name in ["mac","touch"]:
    use(name,6)
    use(name,6,"check")
edit("mac",6)
delete("mac",6)
edit("stdin",5)
delete("stdin",5)
use("stdin")
use("environment",5)
bind("--env","environment",0)
bind("--user","stdin",5)
bind("--env","stdin",5)
bind("--user","nouser",5)
bind("--env","nouser",0)
bind("--user","useronly",0)
bind("--env","useronly",5)
use("useronly",5)
with tempfile.TemporaryDirectory() as root:
    folder=Path(root)/"project"
    nested=folder/"src"
    sibling=Path(root)/"project-copy"
    nested.mkdir(parents=True)
    (folder/".git").mkdir()
    sibling.mkdir()
    (folder/"escape").symlink_to(sibling,target_is_directory=True)
    seed("folder",folder)
    use("folder",work=folder)
    use("folder",work=nested)
    use("folder",status=4,work=sibling)
    use("folder",status=4,work=folder/"escape")
    program=folder/"sample"
    shutil.copy("/usr/bin/true",program)
    seed("program",program)
    use("program",path=program)
    use("program",5)
    shutil.copy("/usr/bin/false",program)
    use("program",5,path=program)
    marker=folder/"marker"
    cli("run","--env","X=one","--stdin","expired","--","/usr/bin/touch",marker,status=5)
    assert not marker.exists()
    cli("run","--env","X=one","--stdin","mac","--","/usr/bin/touch",marker,status=6)
    assert not marker.exists()
    cli("check","--stdin","one","--","/usr/bin/touch",marker)
    assert not marker.exists()
    cli("run","--user","USER_NAME=one","--stdin","one","--","/usr/bin/touch",marker)
    assert marker.exists()
    use("one",5)
cli("add","single","--stdin","--access","once",data=b"temporary-test-value")
def attempt(_):
    return subprocess.run([tool,"--no-prompt","run","--stdin","single","--","/usr/bin/true"],
                          capture_output=True,timeout=15).returncode
with concurrent.futures.ThreadPoolExecutor(12) as workers:
    results=list(workers.map(attempt,range(12)))
assert results.count(0)==1 and results.count(5)==11, results
print("12 concurrent attempts spent exactly one grant.")
edit("single",0)
use("single",5)
cli("replace","single","--stdin","--access","once",data=b"value",status=2)
cli("add","short","--stdin","--access","5m",data=b"key")
use("short")
cli("add","hidden","--stdin","--access","blocked",data=b"key")
use("hidden",4)
setting("paused")
cli("list",status=5)
cli("has","short",status=5)
use("short",5)
cli("add","new","--stdin",data=b"new",status=5)
edit("short",5)
delete("short",5)
setting("unattended")
use("short")
setting("ask")
cli("add","new","--stdin","--access","once",data=b"new",status=5)
cli("add","new","--stdin",data=b"new")
use("new",6)
use("short")
setting("no-create")
cli("add","next","--stdin",data=b"next",status=5)
setting("ask-create")
cli("add","next","--stdin",data=b"next",status=6)
print(f"{checks} permission checks passed.")

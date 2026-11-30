#!/usr/bin/env python3
"""Drive natmap-bot through mock.py's Telegram API (run on the lab host).

Usage: check_bot.py CONTROL_URL VM_COMMAND...   (VM_COMMAND runs a shell command on the router)
"""
import json
import subprocess
import sys
import time

CTL, VM = sys.argv[1], sys.argv[2:]
ME, STRANGER = 4242, 666
seq = int(time.time())


def ctl(what, data=None):
    cmd = ["ip", "netns", "exec", "fcl-wan", "curl", "-fsS", "-m", "10", f"{CTL}/ctl/{what}"]
    if data is not None:
        cmd += ["-d", json.dumps(data)]
    return json.loads(subprocess.run(cmd, capture_output=True, text=True, check=True, timeout=20).stdout)


def vm(cmd):
    return subprocess.run([*VM, cmd], capture_output=True, text=True, timeout=60).stdout.strip()


def wait(cond, what, secs=20):
    end = time.time() + secs
    while time.time() < end:
        got = cond()
        if got:
            return got
        time.sleep(0.3)
    sys.exit(f"FAIL: {what}")


def update(**kw):
    global seq
    seq += 1
    ctl("update", {"update_id": seq, **kw})


def say(text, user=ME, chat="private", date=None):
    ctl("calls")
    update(message={"message_id": seq, "date": date or int(time.time()), "text": text,
                    "from": {"id": user}, "chat": {"id": user, "type": chat}})


def tap(data, user=ME, message=77):
    ctl("calls")
    update(callback_query={"id": f"q{seq}", "from": {"id": user}, "data": data,
                           "message": {"message_id": message, "chat": {"id": user, "type": "private"}}})


def sent(method="sendMessage", secs=20):
    out = []

    def got():
        out.extend(c["data"] for c in ctl("calls") if c["path"].endswith("/" + method))
        return out
    return wait(got, f"no {method} call", secs)[0]


def ask(text):
    say(text)
    msg = sent()
    buttons = msg.get("reply_markup", {}).get("inline_keyboard")
    assert buttons, f"{text!r}: no question but {msg['text']!r}"
    return msg["text"], [b["callback_data"] for b in buttons[0]]


def confirm(text):
    _, (yes, _) = ask(text)
    tap(yes)
    return sent("editMessageText")["text"]


def refused(text, why):
    say(text)
    msg = sent()
    assert why in msg["text"] and "reply_markup" not in msg, f"{text!r}: {msg!r}"


def silent(what, secs=3):
    time.sleep(secs)
    got = [c for c in ctl("calls") if not c["path"].endswith("setMyCommands")]
    assert not got, f"{what}: {got!r}"


def ok(text):
    print(f"PASS: {text}", flush=True)


def conf():
    return vm("uci -q show natmap")


before = conf()
say("/list", user=STRANGER)
silent("a stranger got an answer")
say("/list", chat="group")
silent("a group got an answer")
tap("del:item1", user=STRANGER)
silent("a stranger's button worked")
assert "ignoring user 666" in vm("logread -e 'ignoring user'"), "stranger not logged"
ok("bot: strangers and groups get no answer, the user ID is logged")

say("/list", date=int(time.time()) - 3600)
assert "offline" in sent()["text"]
ok("bot: a command that waited for an hour is not executed")

say("/list")
msg = sent()
assert "web \"quoted\"" in msg["text"] and "100.64.0." in msg["text"], msg
assert any("item1" in b[0]["callback_data"] for b in msg["reply_markup"]["inline_keyboard"])
ok("bot: /list shows items and public addresses")

refused("/add tcp 9100 192.168.1.1", "router itself")
refused("/add tcp 9100 8.8.8.8", "not a LAN address")
refused("/add tcp 9100 192.168.1.255", "not a LAN address")
refused("/add tcp 9100 192.168.1.66", "may not be forwarded")
refused("/add tcp 9100 192.168.001.5", "not an IPv4 address")
refused("/add tcp 99999 192.168.1.5", "Usage")
refused("/add tcp 9100 192.168.1.5:0", "not IP or IP:PORT")
refused("/add tcp 8096 192.168.1.5", "is used by")
refused("/set item1 custom_script=/tmp/x", "not valid here")
refused("/set item1 to=127.0.0.1:22", "not a LAN address")
refused("/set global port=1", "no item")
refused("/del ../../etc/passwd", "no item")
refused("/del cfg013c32", "no item")
assert conf() == before, "a refused command changed the config"
ok("bot: router, WAN, denied, malformed and duplicate targets and unknown options are refused")

question, (yes, no) = ask("/add tcp 9100 192.168.1.100:9100 a'b\"; touch /tmp/pwned | `id` <b> 中文")
tap(yes, user=STRANGER)
silent("a stranger confirmed a question")
tap(no)
assert "Cancelled" in sent("editMessageText")["text"]
tap(yes)
assert "expired" in sent("editMessageText")["text"]
assert conf() == before, "config changed without a confirmation"
ok("bot: only the asking user can confirm, and only once")

res = confirm("/add tcp 9100 192.168.1.100:9100 a'b\"; touch /tmp/pwned | `id` <b> 中文")
assert "Added as item" in res, res
sid = res.split("Added as ")[1].split(".")[0]
text = wait(lambda: next((c["data"]["text"] for c in ctl("calls") if c["path"].endswith("/sendMessage")), None),
            "no message about the new public address", 30)
assert "100.64.0." in text and "中文" in text, text
assert vm(f"uci -q get natmap.{sid}.comment") == "a'b\"; touch /tmp/pwned | `id` <b> 中文"
assert vm("ls /tmp/pwned 2>/dev/null") == "", "shell injection through a name"
ok(f"bot: {sid} added after confirmation, its public address reported, the name is only data")

pids = "ubus call service list '{\"name\":\"natmap\"}' | jsonfilter -e '@.natmap.instances.%s.pid'"
first, mine = vm(pids % "item1"), vm(pids % sid)
assert "Changed" in confirm(f"/set {sid} to=192.168.1.100:9101 name=new name=x")
assert vm(f"uci -q get natmap.{sid}.forward_port") == "9101"
assert vm(f"uci -q get natmap.{sid}.comment") == "new name=x"
assert vm(pids % sid) == mine, "a new target restarted natmap"
assert "Changed" in confirm(f"/set {sid} port=9102")
wait(lambda: vm(pids % sid) not in ("", mine), "a new port did not restart natmap")
assert vm(pids % "item1") == first, "another item was restarted"
ok("bot: /set changes one item, others keep running")

vm("uci set natmap.item1.comment=staged")
assert "uncommitted changes" in confirm(f"/off {sid}")
assert vm("uci changes natmap") and "staged" not in vm("cat /etc/config/natmap"), "committed a staged change"
vm("uci revert natmap")
assert "Turned off" in confirm(f"/off {sid}")
assert vm(pids % sid) == "", "still running after /off"
assert "Turned on" in confirm(f"/on {sid}")
wait(lambda: vm(pids % sid), "not running after /on")
mine = vm(pids % sid)
assert "Restarted" in confirm(f"/restart {sid}")
wait(lambda: vm(pids % sid) not in ("", mine), "not restarted")
assert "Deleted" in confirm(f"/del {sid}")
assert vm(pids % sid) == "" and sid not in conf(), "still there after /del"
assert vm(pids % "item1") == first, "another item was restarted"
assert conf() == before, "the config is not what it was"
ok("bot: /off, /on, /restart and /del, nothing is saved while others have staged changes")

ctl("fail", {"status": 500, "count": 2})
say("/help")
tries = []
wait(lambda: tries.extend(c for c in ctl("calls") if c["path"].endswith("/sendMessage")) or len(tries) >= 3,
     "the answer was not retried after API errors", 60)
assert all("NATMap items" in c["data"]["text"] for c in tries)
ok("bot: an answer is retried after API errors")

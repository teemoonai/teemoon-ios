#!/usr/bin/env python3
"""Writes conformance/bootlog.json: boot event logs and what a reader must make of each.

The rule is near.ai's own (its SDK since 2026-12-24): register 3 holds dstack runtime events only, no name has a ":" in it, no
name that is read comes twice before `system-ready`, only names before it are measurements, and a log without it is refused.
Run: python3 -I conformance/tools/make_bootlog.py"""
import hashlib, json, pathlib

RUNTIME = 0x08000001
COMPOSE = '{"docker_compose_file":"services: {}"}'
COMPOSE_HASH = hashlib.sha256(COMPOSE.encode()).hexdigest()
OS, OTHER_OS = "aa" * 32, "bb" * 32
ID, OTHER_ID = "11" * 20, "22" * 20
KMS = "33" * 32
PROVIDER = json.dumps({"name": "kms", "id": "44" * 32}, separators=(",", ":")).encode().hex()


def digest(kind, name, payload):
    return hashlib.sha384(kind.to_bytes(4, "little") + b":" + name.encode() + b":" + bytes.fromhex(payload)).hexdigest()


def event(name, payload="", kind=RUNTIME, imr=3, stated=None):
    return {"imr": imr, "event_type": kind, "event": name, "event_payload": payload,
            "digest": digest(kind, name, payload) if stated is None else stated}


def replay(events):
    register = bytes(48)
    for e in events:
        if e["imr"] == 3:
            register = hashlib.sha384(register + bytes.fromhex(e["digest"] or digest(e["event_type"], e["event"], e["event_payload"]))).digest()
    return register.hex()


READY = event("system-ready")
BOOT = [event("firmware", "00", kind=1, imr=0), event("system-preparing"), event("app-id", "55" * 20), event("compose-hash", COMPOSE_HASH),
        event("instance-id", ID), event("boot-mr-done"), event("mr-kms", KMS), event("os-image-hash", OS), event("key-provider", PROVIDER)]
CLEAN = BOOT + [READY]
GOOD = {"composeHash": COMPOSE_HASH, "osImageHash": OS, "instanceID": ID, "mrKMS": KMS, "keyProvider": PROVIDER}
cases = []


def case(name, why, events, check, measured=None, rtmr3=None, os_image=OS, app_compose=COMPOSE):
    cases.append({"name": name, "why": why, "events": events, "rtmr3": rtmr3 or replay(events or []), "osImageHash": os_image, "appCompose": app_compose,
                  "check": check, "measured": measured})


def without(name): return [e for e in CLEAN if e["event"] != name]


case("a clean boot", "every name once, then system-ready", CLEAN, "matches", GOOD)
case("other events after the boot", "software may write to the register once the boot is over", CLEAN + [event("app-started", "01")], "matches", GOOD)
case("an empty stated digest", "a runtime event's digest is computed, so it need not be stated", [dict(e, digest="") if e["imr"] == 3 else e for e in CLEAN], "matches", GOOD)
for name, forged, claimed in [("os-image-hash", OTHER_OS, "osImageHash"), ("instance-id", OTHER_ID, "instanceID"), ("compose-hash", "cc" * 32, "composeHash"),
                              ("mr-kms", "66" * 32, "mrKMS"), ("key-provider", "7b7d", "keyProvider")]:
    case(f"a second {name} after system-ready", "it measures nothing: the boot's own stands", CLEAN + [event(name, forged)], "matches", GOOD)
    case(f"a second {name} before system-ready", "which one the boot wrote can't be told", BOOT + [event(name, forged), READY], "mismatch:twice")
case("the same instance-id twice before system-ready", "twice is twice, whatever it says", BOOT + [event("instance-id", ID), READY], "mismatch:twice")
case("the forged os-image-hash the report claims", "the unsigned field agrees with the event after the boot, not with the boot",
     CLEAN + [event("os-image-hash", OTHER_OS)], "mismatch:osImageHash", GOOD, os_image=OTHER_OS)
case("an os-image-hash only after system-ready", "the boot measured none", without("os-image-hash") + [event("os-image-hash", OTHER_OS)], "matches",
     {k: v for k, v in GOOD.items() if k != "osImageHash"}, os_image=OTHER_OS)
case("an instance-id only after system-ready", "the boot named no instance", without("instance-id") + [event("instance-id", OTHER_ID)], "matches",
     {k: v for k, v in GOOD.items() if k != "instanceID"})
case("a compose-hash only after system-ready", "the boot measured no compose file", without("compose-hash") + [event("compose-hash", COMPOSE_HASH)], "absent",
     {k: v for k, v in GOOD.items() if k != "composeHash"})
case("no system-ready", "nothing says where the boot ended", BOOT, "mismatch:noSystemReady")
case("system-ready in another register", "it is register 3's that counts", BOOT + [event("system-ready", imr=2)], "mismatch:noSystemReady")
case("a system-ready of another type", "its name isn't in its digest", BOOT + [event("system-ready", kind=1)], "mismatch:event")
case("a name with a colon", "the digest is also that of system-ready with another payload", BOOT + [event("system-ready:", "")], "mismatch:event")
case("a name with a colon after system-ready", "the whole log is held to the rule", CLEAN + [event("os-image-hash:aa", "01")], "mismatch:event")
case("an os-image-hash of another type", "its name isn't in its digest, so anyone may have written it", BOOT[:-1] + [event("os-image-hash", OTHER_OS, kind=0x80000006), READY], "mismatch:event")
case("another type after system-ready", "the whole log is held to the rule", CLEAN + [event("x", "01", kind=0x80000006)], "mismatch:event")
case("a stated digest that isn't the event's", "the payload shown isn't the one measured",
     [dict(e, event_payload=OTHER_OS) if e["event"] == "os-image-hash" else e for e in CLEAN], "mismatch:eventDigest", rtmr3=replay(CLEAN))
case("an unread event whose stated digest isn't its own", "every event is held to it, not only the ones that are read",
     [dict(e, event_payload="01") if e["event"] == "boot-mr-done" else e for e in CLEAN], "mismatch:eventDigest", rtmr3=replay(CLEAN))
case("another register value", "the log isn't the one the quote signs", CLEAN, "mismatch:rtmr3", rtmr3="ee" * 48)
case("a dropped event", "the log isn't the one the quote signs", without("instance-id"), "mismatch:rtmr3", rtmr3=replay(CLEAN))
case("nothing in register 3", "a log that is there and says nothing", [BOOT[0]], "mismatch:noSystemReady")
case("another compose file", "the file served isn't the one measured", CLEAN, "mismatch:composeHash", GOOD, app_compose=COMPOSE + " ")
case("another guest image named", "the unsigned field isn't the one measured", CLEAN, "mismatch:osImageHash", GOOD, os_image=OTHER_OS)
case("no log", "absent is not a mismatch; a model's enclave without one is not sent to", None, "absent")
case("an empty log", "as none", [], "absent")

# A report near.ai's SDK verified: its reading counts, and the app's own list, when there is one, must say the same. `events` is
# info.tcb_info.event_log; the SDK read the report's own event_log, which `sdk` is the measurements of.
verified = []


def beside(name, why, events, check, sdk=None, os_image=OS):
    verified.append({"name": name, "why": why, "events": events, "rtmr3": replay(CLEAN), "osImageHash": os_image, "sdk": {k: v for k, v in (sdk or GOOD).items() if k != "keyProvider"}, "check": check})


beside("both lists say the same", "the app's own list is there and agrees", CLEAN, "matches")
beside("no list of the app's own", "the SDK's reading is enough", None, "matches")
beside("an empty list of the app's own", "as none", [], "matches")
beside("the SDK's hex with a prefix and capitals", "the log may write it so", CLEAN, "matches", {k: "0x" + v.upper() for k, v in GOOD.items()})
beside("the app's own list lacks an event", "it says something else than the quote", without("instance-id"), "mismatch:rtmr3")
beside("the app's own list has another payload", "it says something else than the quote", [dict(e, event_payload=OTHER_OS) if e["event"] == "os-image-hash" else e for e in CLEAN], "mismatch:eventDigest")
for name, value in [("instanceID", OTHER_ID), ("osImageHash", OTHER_OS), ("mrKMS", "66" * 32), ("composeHash", "cc" * 32)]:
    beside(f"the SDK read another {name}", "two readings of one report", CLEAN, "mismatch:otherReading", {**GOOD, name: value})
beside("the SDK read no instanceID", "two readings of one report", CLEAN, "mismatch:otherReading", {k: v for k, v in GOOD.items() if k != "instanceID"})
beside("no list, and another guest image named", "the unsigned field isn't the one measured", None, "mismatch:osImageHash", os_image=OTHER_OS)
beside("no list, and the boot named no compose file", "a model's enclave without one is not sent to", None, "absent", {k: v for k, v in GOOD.items() if k != "composeHash"})

# A report carries two logs of the model's boot: its own event_log (top) and info.tcb_info.event_log (tcb). The first that replays to the
# quote is the one read; near.ai writes to the register while it runs, so the other may be any number of events behind it, or, read a
# moment after the quote, go on beyond it. The compose manager's (manager) comes with its own quote and is not read.
reports = []


def key_event(n):
    """A replica's key, written to the register while it runs; near.ai writes one each time a key changes."""
    return event("nearai-replica-report-key-v1", json.dumps({"key_id": "%016x" % n, "boot_id": str(n)}, separators=(",", ":")).encode().hex())


def bare(events):
    """As the top list and the manager's come: register 3's digests left empty."""
    if not isinstance(events, list):
        return events   # not there, or a list sent some other way
    return [dict(e, digest="") if e["imr"] == 3 else e for e in events]


def report(name, why, check, quote, top=None, tcb=None, manager=None, measured=None, os_image=OS, tcb_info_as_text=False):
    reports.append({"name": name, "why": why, "top": bare(top), "tcb": tcb, "manager": bare(manager), "rtmr3": replay(quote),
                    "osImageHash": os_image, "appCompose": COMPOSE, "check": check, "measured": measured})
    if tcb_info_as_text:
        reports[-1]["tcbInfoAsText"] = True


NOW = CLEAN + [key_event(n) for n in range(12)]
LAGS = "a list kept beside the quote lags; it says nothing the chosen one doesn't"
for behind, name in [(0, "both lists say the same, twelve events after the boot"), (1, "one list one event behind"), (3, "one list several behind"),
                     (12, "one list from before anything was written after the boot")]:
    report(name, LAGS, "matches", NOW, top=NOW, tcb=NOW[:len(NOW) - behind], measured=GOOD)
report("the top list is the one behind", "whichever replays is read", "matches", NOW, top=NOW[:-2], tcb=NOW, measured=GOOD)
report("only tcb_info's list, and it replays", "one list is enough", "matches", NOW, tcb=NOW, measured=GOOD)
report("only tcb_info's list, and it is behind", "no list replays", "mismatch:rtmr3", NOW, tcb=NOW[:-1])
report("every list is behind the quote", "no list replays", "mismatch:rtmr3", NOW, top=NOW[:-1], tcb=NOW[:-2])
report("every list is longer than the quote's", "a list is never cut to fit the quote", "mismatch:rtmr3", NOW[:-1], top=NOW, tcb=NOW)
for ahead, name in [(1, "one list one event ahead"), (3, "one list several ahead")]:
    report(name, "read a moment after the quote; nothing is read from the rest", "matches", NOW[:-ahead], top=NOW[:-ahead], tcb=NOW, measured=GOOD)
report("the top list is the one ahead", "whichever replays is read", "matches", NOW[:-1], top=NOW, tcb=NOW[:-1], measured=GOOD)
report("ahead, with an edit inside what both have", "a difference where both speak", "mismatch:otherReading", NOW[:-1], top=NOW[:-1],
       tcb=[event("os-image-hash", OTHER_OS) if e["event"] == "os-image-hash" else e for e in NOW])
for named, payload in [("compose-hash", "cc" * 32), ("instance-id", OTHER_ID), ("app-id", "01" * 20), ("os-image-hash", OTHER_OS),
                       ("key-provider", "7b7d"), ("mr-kms", "02" * 32)]:
    report("ahead, and " + named + " in the part nothing proves", "the copy claims another identity", "mismatch:otherReading", NOW,
           top=NOW, tcb=NOW + [event(named, payload)])
report("ahead, with a payload its digest isn't of", "the payload shown isn't the one measured", "mismatch:eventDigest", NOW[:-1], top=NOW[:-1],
       tcb=NOW[:-1] + [dict(NOW[-1], event_payload=OTHER_OS)])
report("a list behind, with an edited event", "not the same where both speak", "mismatch:otherReading", NOW, top=NOW,
       tcb=[event("os-image-hash", OTHER_OS) if e["event"] == "os-image-hash" else e for e in NOW[:-1]])
report("a list behind, with a payload its digest isn't of", "the payload shown isn't the one measured", "mismatch:eventDigest", NOW, top=NOW,
       tcb=[dict(e, event_payload=OTHER_OS) if e["event"] == "os-image-hash" else e for e in NOW[:-1]])
report("a list with two events swapped", "not the same where both speak", "mismatch:otherReading", NOW, top=NOW, tcb=NOW[:-3] + [NOW[-2], NOW[-3]])
report("a list with an event missing in the middle", "not the same where both speak", "mismatch:otherReading", NOW, top=NOW, tcb=NOW[:3] + NOW[4:])
OTHER = [event("instance-id", OTHER_ID) if e["event"] == "instance-id" else e for e in CLEAN]
report("another machine's list beside the right one", "two machines in one report", "mismatch:otherReading", NOW, top=NOW, tcb=OTHER)
report("another machine's list alone", "it isn't this quote's", "mismatch:rtmr3", NOW, tcb=OTHER)
report("the chosen list edited and the other behind", "no list replays", "mismatch:rtmr3", NOW,
       top=[event("os-image-hash", OTHER_OS) if e["event"] == "os-image-hash" else e for e in NOW], tcb=NOW[:-1])
report("the compose manager's list is another machine's", "it is not read", "matches", NOW, top=NOW, tcb=NOW, manager=OTHER, measured=GOOD)
report("only the compose manager's list replays", "it is not read", "mismatch:rtmr3", NOW, top=NOW[:-1], tcb=NOW[:-3], manager=NOW)
report("another compose-hash written after the boot", "it measures nothing: the boot's own stands", "matches", CLEAN + [event("compose-hash", "cc" * 32)],
       top=CLEAN + [event("compose-hash", "cc" * 32)], tcb=CLEAN, measured=GOOD)
report("the image the report claims is the one written after the boot", "the unsigned field is held to the boot's", "mismatch:osImageHash",
       CLEAN + [event("os-image-hash", OTHER_OS)], top=CLEAN + [event("os-image-hash", OTHER_OS)], tcb=CLEAN, measured=GOOD, os_image=OTHER_OS)

# Every way a list can be there or not.
report("no list at all", "nothing to read", "absent", NOW)
report("both lists empty", "an empty list is not there", "absent", NOW, top=[], tcb=[])
report("the top list empty beside a proven one", "an empty list is not there", "matches", NOW, top=[], tcb=NOW, measured=GOOD)
report("only the top list, and it replays", "one list is enough", "matches", NOW, top=NOW, measured=GOOD)
report("only the top list, and it is behind", "no list replays", "mismatch:rtmr3", NOW, top=NOW[:-1])
report("the top list as JSON in a text", "read as the list it holds", "matches", NOW, top=json.dumps(bare(NOW)), tcb=NOW[:-1], measured=GOOD)
report("tcb_info's list as JSON in a text", "read as the list it holds", "matches", NOW, tcb=json.dumps(NOW), measured=GOOD)
report("tcb_info as a text", "tcb_info may be sent as JSON in a text", "matches", NOW, top=NOW[:-1], tcb=NOW, measured=GOOD, tcb_info_as_text=True)
for what, unreadable in [("a text that is no JSON", "no list"), ("an empty text", ""), ("an object", {}),
                         ("a row with no digest", [{"imr": 3, "event_type": RUNTIME, "event": "system-ready", "event_payload": ""}])]:
    report(what + " beside a proven list", "a copy nobody can read blocks: it may say something else", "mismatch:otherReading", NOW, top=NOW,
           tcb=unreadable)
report("an unreadable list alone", "nothing to read it by", "mismatch:otherReading", NOW, tcb="no list")
report("a proven top list beside an unreadable one, the other way round", "either copy", "mismatch:otherReading", NOW, top="no list", tcb=NOW)
# The reason given when no list replays: what is wrong with tcb_info's, else with the first that can be read.
wrong = [dict(e, event_payload=OTHER_OS) if e["event"] == "os-image-hash" else e for e in NOW]
report("none replays: tcb_info's list states a wrong digest", "tcb_info's reason first", "mismatch:eventDigest", NOW, top=NOW[:-1], tcb=wrong)
report("none replays: tcb_info's list is behind, the top one edited", "tcb_info's reason first", "mismatch:rtmr3", NOW, top=wrong[:-1], tcb=NOW[:-1])
report("none replays: tcb_info's list unreadable, the top one behind", "the first that can be read", "mismatch:rtmr3", NOW, top=NOW[:-1], tcb="no list")
unready = BOOT + [key_event(0)]
report("the proven list never says system-ready", "it does not say where the boot ended", "mismatch:noSystemReady", unready, top=unready, tcb=unready)
twice = [e for e in CLEAN if e["event"] == "compose-hash"] + CLEAN
report("the proven list names something twice", "one boot says it once", "mismatch:twice", twice, top=twice, tcb=twice)
# What the proven log says, held to the report.
no_compose = without("compose-hash")
report("the proven list names no compose file", "a model's enclave without one is not sent to", "absent", no_compose, top=no_compose, tcb=no_compose,
       measured={k: v for k, v in GOOD.items() if k != "composeHash"})
other_compose = [event("compose-hash", "cc" * 32) if e["event"] == "compose-hash" else e for e in CLEAN]
report("the proven list names another compose file", "not the one the report serves", "mismatch:composeHash", other_compose, top=other_compose,
       tcb=other_compose, measured=dict(GOOD, composeHash="cc" * 32))

out = pathlib.Path(__file__).resolve().parents[1] / "bootlog.json"
out.write_text(json.dumps({"about": "Generated by conformance/tools/make_bootlog.py. events: info.tcb_info.event_log. check: matches, absent or mismatch:<why>. "
                           "measured: what the boot named, hex; null when the log is absent or refused; a missing member is one it didn't name. "
                           "verified: a report near.ai's SDK verified; sdk is what it measured, events the app's own list. "
                           "reports: a report's lists (null: not there); top and tcb are read, the first that replays; the other may be behind it or ahead of it, never different where both speak, and no identity event where only it speaks; manager is not read. A list may be a text holding JSON (or, where it holds none, nobody can read it); tcbInfoAsText: send tcb_info as a text.",
                           "cases": cases, "verified": verified, "reports": reports}, indent=1) + "\n")
print(len(cases), "cases,", len(verified), "verified,", len(reports), "reports")

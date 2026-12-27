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

out = pathlib.Path(__file__).resolve().parents[1] / "bootlog.json"
out.write_text(json.dumps({"about": "Generated by conformance/tools/make_bootlog.py. events: info.tcb_info.event_log. check: matches, absent or mismatch:<why>. "
                           "measured: what the boot named, hex; null when the log is absent or refused; a missing member is one it didn't name. "
                           "verified: a report near.ai's SDK verified; sdk is what it measured, events the app's own list.",
                           "cases": cases, "verified": verified}, indent=1) + "\n")
print(len(cases), "cases")

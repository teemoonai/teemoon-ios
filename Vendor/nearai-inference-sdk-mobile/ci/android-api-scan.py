"""Fails if the AAR, or the library classes it reaches, references a platform API above minSdk.

    python3 ci/android-api-scan.py --min-sdk 26 --api-versions .../api-versions.xml \
        --aar android-release.aar [--lib some-library.jar ...]
    python3 ci/android-api-scan.py --min-sdk 26 --api-versions .../api-versions.xml \
        --jar inference-sdk.jar --lib bcprov.jar

Starts from every class in the AAR (classes.jar and libs/*.jar), and in each --jar (a plain jar that
ships to Android without being in the AAR, such as the high-level SDK), and follows class
references into the --lib jars, so only the library classes that those can reach are checked. Each member that a
reached class references (method, field or class) on a platform type is looked up in Android's
api-versions.xml, from the SDK, with its superclasses and interfaces. It is a failure when it was
added after --min-sdk, or when a java/javax type is not on Android at all.

Kotlin's standard library and kotlinx-serialization are not followed: both are built for Android
and choose their platform calls at run time. ALLOWED lists the references that are guarded where
they are made, each with the reason. The library reaches no third-party runtime but
kotlinx-serialization, and the scan covers the library's own classes.
"""
import argparse
import io
import os
import struct
import sys
import xml.etree.ElementTree as ET
import zipfile

# (class that makes the reference, referenced member): why it is safe below the API level.
ALLOWED = {
    # Compiled against Java 9 or later, where ByteBuffer overrides flip() with its own type. D8 rewrites the call to
    # Buffer.flip() below API 34 (seen in its output for minSdk 26), and from API 34 the platform has the method.
    ("org/snakeyaml/engine/v2/scanner/ScannerImpl", "java/nio/ByteBuffer.flip()Ljava/nio/ByteBuffer;"): "rewritten by D8",
    ("org/bouncycastle/asn1/x500/style/IETFUtils", "java/lang/StringBuilder.setLength(I)V"):
        "public in android.jar and there since API 1; api-versions.xml leaves it out, because StringBuilder has it from a class that is hidden",
}

# Static and default methods that D8 backports (rewrites into code of the app's own) when it dexes
# the app for a lower minSdk, so they run on any API level.
BACKPORTED = {
    "java/util/List.of", "java/util/List.copyOf", "java/util/Set.of", "java/util/Set.copyOf",
    "java/util/Map.of", "java/util/Map.copyOf", "java/util/Map.entry", "java/util/Map.ofEntries",
    "java/util/Objects.requireNonNullElse", "java/util/Objects.requireNonNullElseGet",
    "java/util/Optional.isEmpty",
}

PLATFORM_PREFIXES = ("java/", "javax/", "android/", "dalvik/", "org/json/", "org/w3c/", "org/xml/", "sun/")
POLYMORPHIC = {"java/lang/invoke/MethodHandle", "java/lang/invoke/VarHandle"}
# Bootstrap methods of invokedynamic call sites that D8 rewrites into plain code (lambdas, string
# concatenation, records, switches), so they are never called on the device.
DESUGARED = {
    "java/lang/invoke/LambdaMetafactory", "java/lang/invoke/StringConcatFactory",
    "java/lang/runtime/ObjectMethods", "java/lang/runtime/SwitchBootstraps",
}


def parse_level(text):
    """An API level as (major, minor). SDKs to platform 36 write whole numbers ("28"); platform 37
    writes a minor version too ("37.0", "36.1"). An API added in 36.1 is not on every API 36 device,
    so it sorts above 36."""
    major, _, minor = text.strip().partition(".")
    return int(major), int(minor or 0)


def show_level(level):
    return f"{level[0]}" if level[1] == 0 else f"{level[0]}.{level[1]}"


def read_api(path):
    """class -> (since, supers, {member: since}), each level as parse_level gives it."""
    api = {}
    for cls in ET.parse(path).getroot().iter("class"):
        since = parse_level(cls.get("since", "1"))
        supers = [e.get("name") for e in cls if e.tag in ("extends", "implements")]
        members = {}
        for m in cls:
            if m.tag in ("method", "field"):
                members[m.get("name")] = parse_level(m.get("since")) if m.get("since") else since
        api[cls.get("name")] = (since, supers, members)
    return api


def member_since(api, owner, member, seen=None):
    """The API level that added `member` (name+descriptor, or field name) on `owner`, or None."""
    seen = seen or set()
    if owner in seen or owner not in api:
        return None
    seen.add(owner)
    since, supers, members = api[owner]
    if member in members:
        return max(since, members[member])
    if owner in POLYMORPHIC and "(" in member:
        name = member.split("(")[0]
        for key, level in members.items():
            if key.split("(")[0] == name:
                return max(since, level)
    for parent in supers:
        found = member_since(api, parent, member, seen)
        if found is not None:
            return found
    return None


def references(data):
    """(this class, referenced classes, [(owner, member)]) from a class file's constant pool."""
    count = struct.unpack_from(">H", data, 8)[0]
    pool = [None] * count
    i, offset = 1, 10
    while i < count:
        tag = data[offset]
        if tag == 1:
            length = struct.unpack_from(">H", data, offset + 1)[0]
            pool[i] = ("utf8", data[offset + 3:offset + 3 + length].decode("utf-8", "replace"))
            offset += 3 + length
        elif tag in (3, 4):
            offset += 5
        elif tag in (5, 6):
            offset += 9
            i += 1
        elif tag in (7, 8, 16, 19, 20):
            pool[i] = ("class" if tag == 7 else "other", struct.unpack_from(">H", data, offset + 1)[0])
            offset += 3
        elif tag in (9, 10, 11):
            pool[i] = ("ref", struct.unpack_from(">HH", data, offset + 1))
            offset += 5
        elif tag == 12:
            pool[i] = ("nat", struct.unpack_from(">HH", data, offset + 1))
            offset += 5
        elif tag in (15,):
            offset += 4
        elif tag in (17, 18):
            offset += 5
        else:
            raise ValueError(f"constant pool tag {tag}")
        i += 1

    def utf8(index):
        return pool[index][1]

    def class_name(index):
        return utf8(pool[index][1])

    this = class_name(struct.unpack_from(">H", data, offset + 2)[0])
    classes, members = set(), []
    for entry in pool:
        if entry and entry[0] == "class":
            name = utf8(entry[1])
            while name.startswith("["):
                name = name[1:]
            if name.startswith("L") and name.endswith(";"):
                name = name[1:-1]
            if len(name) > 1:
                classes.add(name)
        elif entry and entry[0] == "ref":
            owner = class_name(entry[1][0])
            name_index, type_index = pool[entry[1][1]][1]
            name, descriptor = utf8(name_index), utf8(type_index)
            members.append((owner, name + descriptor if descriptor.startswith("(") else name))
    return this, classes, members


def jar_classes(data):
    out = {}
    with zipfile.ZipFile(io.BytesIO(data)) as jar:
        for name in jar.namelist():
            if name.endswith(".class") and not name.startswith("META-INF/"):
                out[name[:-6]] = jar.read(name)
    return out


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--min-sdk", type=int, required=True)
    parser.add_argument("--api-versions", required=True)
    parser.add_argument("--aar")
    parser.add_argument("--jar", action="append", default=[])
    parser.add_argument("--lib", action="append", default=[])
    args = parser.parse_args()
    if not args.aar and not args.jar:
        parser.error("give --aar, --jar or both: there is nothing to start from")

    roots = {}
    if args.aar:
        with zipfile.ZipFile(args.aar) as aar:
            for name in aar.namelist():
                if name == "classes.jar" or (name.startswith("libs/") and name.endswith(".jar")):
                    roots.update(jar_classes(aar.read(name)))
    for path in args.jar:
        with open(path, "rb") as f:
            roots.update(jar_classes(f.read()))
    if not roots:
        sys.exit("no classes to start from: the scan would pass without checking anything")
    library = {}
    for path in args.lib:
        with open(path, "rb") as f:
            library.update(jar_classes(f.read()))

    api = read_api(args.api_versions)
    parsed = {}
    queue = list(roots)
    reached = set(queue)
    while queue:
        name = queue.pop()
        data = roots.get(name) or library.get(name)
        this, classes, members = references(data)
        parsed[name] = members
        for other in classes:
            if other not in reached and (other in roots or other in library):
                reached.add(other)
                queue.append(other)
        # A platform class used only as a type still has to exist.
        parsed[name] = members + [(c, None) for c in classes]

    failures, allowed_used = [], set()
    for name in sorted(parsed):
        for owner, member in parsed[name]:
            if not owner.startswith(PLATFORM_PREFIXES) or owner in DESUGARED:
                continue
            if owner not in api:
                if owner.startswith(("java/", "javax/")):
                    failures.append(f"{name}: {owner} is not on Android")
                continue
            if member is None:
                level = api[owner][0]
                shown = owner
            else:
                level = member_since(api, owner, member)
                shown = f"{owner}.{member}"
                if level is None:
                    if (name, shown) in ALLOWED:
                        allowed_used.add((name, shown))
                    else:
                        failures.append(f"{name}: {shown} is not on Android")
                    continue
            if level > (args.min_sdk, 0):
                if member is not None and f"{owner}.{member.split('(')[0]}" in BACKPORTED:
                    continue
                if (name, shown) in ALLOWED:
                    allowed_used.add((name, shown))
                    continue
                failures.append(f"{name}: {shown} needs API {show_level(level)}")
    failures = sorted(set(failures))
    origin = "the AAR" if args.aar and not args.jar else ", ".join(os.path.basename(p) for p in ([args.aar] if args.aar else []) + args.jar)
    print(f"checked {len(parsed)} classes reached from {origin} against API {args.min_sdk}")
    for name, shown in sorted(allowed_used):
        print(f"allowed: {name}: {shown} ({ALLOWED[(name, shown)]})")
    if failures:
        print(f"{len(failures)} references above API {args.min_sdk}:", file=sys.stderr)
        print("\n".join(failures), file=sys.stderr)
        sys.exit(1)


if __name__ == "__main__":
    main()

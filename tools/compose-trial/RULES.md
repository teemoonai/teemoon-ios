# How both apps read a Compose file

One parsed tree, every reader on it. A file is read as Docker Compose and near.ai's Go library both read it, or refused whole. A refused
file is "couldn't check" (orange), never a failed check, and hides no failure beside it. `cases.json` (`teemoonTests/Fixtures/compose/`)
holds each rule below; both apps have it byte for byte. The words are the same too, except that any refusal answers
`a file the library doesn't read`: the two libraries do not stop at the same place.

## The text and the tree (as in near.ai's shared SDK, in its words)

`a file over the limit` (8 MiB) · `a line over the limit` (64 KiB) · `a tab` · `a carriage return` (one alone) · `a control character`
(U+0085 too) · `a line or paragraph separator` · `a byte order mark inside the text` · `a noncharacter` · `a directive` · `a document marker`
(one bare `---` before the first key is fine) · `an alias as a key` · `a complex key` · `a collection as a key` · `a tag` · `a key twice`
(names are compared byte for byte; Swift's library refuses two it calls equal) · `a key that is not a string` · `an anchor's name, or one given
twice` · `a merge key` (in the file or in `services`) · `a quoted merge key` · `a merge of something else` · `an alias merged and used again
beside it` · `services is an alias` · `a service is an alias` · `a plain scalar the libraries do not read alike` (`<<`, a leading `?`; in
brackets a quote, a `?`, a lone `-`) · `an escape the libraries do not read alike` · `a comment without a space before it` · `text after a
closing quote` · `blank lines indented further than their block` · `a key without a space after its colon` · `a quoted scalar of a flow
collection over several lines` · `a flow collection that goes on at the indentation it began at` · `nesting` (64) · `a file of too many
parts` (50 000) · `aliases that grow` (over 1000 parts and 20 times the file, or over 2 000 000 bytes written out again)

- A merge brings only the keys the mapping lacks, the first of a list first. A null of its own that a merge has too: `a merge key beside a null value`.
- **A plain word is a string** unless it is null, `true`/`false`, `.inf`, `.nan`, or may be a number, date or time: it begins with a sign, a dot or
  a digit, has a digit, and besides digits and `+-._: ` has no letter, or `0x`/`0o`/`0b` first, or one `e`, or only `t` and `z`. So `-c`,
  `--decode`, `0.0.0.0` (digits and two dots) and a commit's hash are strings; `5`, `1:30`, `123e4567`, `0x1F` and `2001-01-01` are not.
- **A text block at the end of a file without a line end** is read, without a line end. (snakeyaml-engine adds one: take it off.)

## What the file stands in

A text whose first character after JSON's white space (space, tab, line ends) is `{` is dstack's manifest, opened as strict JSON (RFC 8259) or not at all:
`a manifest that isn't plain JSON`. Refused besides: a name twice in one object, a number no double holds (too big, or so small that it would read as 0), a raw control character, half a
surrogate pair, a comma at the end, a comment, `NaN`, more than 64 levels. Then `docker_compose_file` is looked up in what was parsed, its name after
JSON's escapes; without one the text is a Compose file written as JSON. Each app decodes every value with its platform's or its library's decoder and refuses in front of it what that one lets pass: the first of two names is
the one Foundation keeps, the last the one dstack's script runs. Any other text is a Compose file.

- **The image list** has the images with a digest that the services name, and then those any other field of the manifest names (a start script can start one),
  shown like the others: near.ai's needs its proof. One that no service of that machine's files names is marked (`scriptOnly` in the cases): its row says "named in the
  start script", it is never the proxy, the engine or part of the recipe whatever its name, and a manifest whose services name no near.ai image isn't verified by it. Of a file that isn't read: what the whole text and every field name.
- **A start script** is said to be there for a manifest that isn't read when its text names a field that runs one.

## The file

- `a key of the file that isn't read: …`: any but `version`, `name`, `services`, `networks`, `volumes`, `configs`, `secrets`, `x-…`. `no services`, `services is not a mapping`, `a service that is no mapping`.
- `a key that isn't read: …` in a service: `extends`, `volumes_from`, `develop`, **`pre_start`** (it runs a container with an image of its own), `post_start`, `pre_stop`, `provider`, `use_api_socket`, `models`, `gpus`, `credential_spec`, and three ways at the machine that no near.ai file uses: `cgroup`, `userns_mode`, `device_cgroup_rules`.
- `a security option that isn't read`: any `security_opt` but `no-new-privileges` (or `no-new-privileges:true`), which near.ai's files have and which takes a right away. `ipc` is read: near.ai's files use it (shared memory).
- `$$` is `$`, `${NAME:-text}` its text (without `$`, braces, a backslash or a line end in it); any other variable makes the whole value **unknown**: not refused, never guessed. For whoever asks, unknown is unread.
- `<key> in a form that isn't read`: text where Docker takes a number or boolean for one, another shape than below. Null is a key that isn't there.
- `command`, `entrypoint`: a list of texts, or one text split at white space with a shell's quotes and backslashes. `a command that Compose may split another way` (one of `` `$();<>|& `` outside quotes), `a command's quote`, `a command's end`.
- `environment`, `labels`: a list (the last of a name counts) or a mapping. A plain whole number below ten digits, `true` and `false` are themselves; any other number or date is unknown. `a variable's name`: a `$` in it.
- `volumes`: `[source:]target[:options]` or the long form; a source of exactly one letter, of any script, is a drive to Docker, so one ASCII letter or one character beyond ASCII is not read; a digit or a sign is a source like the rest. `configs`, `secrets`: a name (at `/name`, `/run/secrets/name`) or the long form. `a place`: a target that doesn't begin with `/`, or has `//`, `.` or `..` in it (a volume's trailing `/` is dropped).
- **`two mounts that may be at one place`**, among the volumes, the configs or the secrets of a service; an unknown target may be any place. Docker keeps the last.
- `extra_hosts`: `name=address`, or `name:address` without a `=`; brackets around an address are dropped. `a host`: no address, a comma, or a variable.

## What the apps don't take of a file they read (`app` in the cases)

`more services than teemoon reads` (256) · `a service with no image: …` · `a service that is built here and has no name for its image: …` ·
`an image in a form that isn't read: …` (unknown, empty, or with a space or a quote in it) · `an image that is built here and may be pulled: …` ·
`a manifest that Docker Compose doesn't run` (its `runner` is another).

## What the apps answer from it (`questions` in the cases)

- **Unread words.** A word of `entrypoint` or `command` whose value is unknown is unread. A shell's script is the word behind `sh`, `bash`, `ash`,
  `dash` or `zsh` (by the last part of its path) and an option with a `c` in it (`-c`, `-lc`; `-o` takes the word behind it). In it, `$NAME` and `${NAME}` are the
  service's own variable of that name when the file says its value; any other `$` and any backquote make the script unread, `$(…)`, `$@` and a name
  the file doesn't set among them. A `$` in any other word is a `$`.
- **The path.** A service behind the ingress with an unread word: the path is ambiguous. The services a command names are looked for in the script
  as the shell gets it, its variables filled in.
- **An nginx text** with a variable of Compose's, a default or not, wherever it stands (a comment, a `map`), is unread for every host: Compose writes the value in before
  nginx splits the text, so it can be a server. An unread nginx makes the path ambiguous, though another serves the host.
- **An engine's settings.** Words are flags as they are; only a shell's script is cut, at white space and at `;`, `&`, `|`, `(`, `)`, `<`, `>`, less the quotes around a
  piece. Of a text with an unknown variable the pieces are used to name the model, never to say a setting holds. The engines asked are all model servers but those
  that serve another model by name (all of them when none names the one asked for, and one with an unread word always): a setting holds when it holds in every one, and an unread word in one leaves each of its settings open ("attention"). The same for
  the proxies, by `MODEL_NAME`. Never the first that mentions an engine.
- **Privileges**, the strongest first. **Control of the machine** (`processAccess`): `docker.sock` anywhere; **any place of the machine** but those below, or one that isn't known;
  `privileged`, a GPU or not; `SYS_ADMIN` without the nvidia runtime; `cap_add` of `ALL`, `SYS_PTRACE`, `SYS_MODULE`, `DAC_READ_SEARCH`, `BPF`, `PERFMON`, `SYS_RAWIO` or `NET_ADMIN` (any case,
  with or without `CAP_`) or of a word that isn't known; any `devices` entry that may be a disk or the machine's memory: all but `/dev/` with `nvidia…`, `dri/`, `kfd`, `infiniband/`, `tdx_guest`, `tdx-guest`, `sev-guest`, `fuse`, `net/tun`, and a name with `=`
  (`nvidia.com/gpu=all`), the nvidia runtime or not. And **what is shared**: `network_mode`, `pid` or `ipc` that names the machine (`host`), a service, a container, or something
  unknown tags the service that says it and the service it names (by its name or `container_name`): each can listen to, read or stop the other. `bridge`, `none`, `default`, `private`,
  `shareable` and an empty text share nothing. **dstack's socket** (`proofAccess`): `dstack.sock` or `tappd.sock` anywhere: its holder can have the hardware sign a proof over data it chooses. **Device
  privilege**: the nvidia runtime (or one that isn't known) with `SYS_ADMIN` or devices. **Logs** (`logAccess`).
- **A place of the machine** is a volume's source that begins with `/`, `.` or `~`, or is of `type: bind` (or of any type but `volume` and `tmpfs`); what a named volume is made of, by its `device`
  (unknown without one, or with another driver; a `type: tmpfs` one whose device is no place and whose options have no `bind` is memory, and one from outside the file is Docker's); and the `file` of a config or a secret the service has. `.`, `..` and double
  slashes are taken out; one that isn't written from the root is any place. The places that are less than control, each with what is under it: `/var/lib/docker/containers`, `/run/log/journal`,
  `/var/log/journal` (what is printed: logs); `/run/dstack.sock`, `/run/tappd.sock`, the same in `/var/run`, and `/var/run/sage-dstack`, near.ai's folder for that socket alone (`proofAccess`).
- **Who sees plaintext** (`sees`): a service with `ohttp_enabled` or `tls_cert`; a model server; and a service that such a terminator's `VLLM_BASE_URL` or `VLLM_BACKEND_URLS` names. An address that
  isn't read, one that is no service of the file, a value that isn't known or an `env_file` there leaves the list open (`sees all`: false): what is known keeps its tag, and the caption says that the
  list couldn't be determined.
- **Whose address it is**, as Docker has it, in any case. First the asker's own `extra_hosts`: a loopback address there is itself; `host-gateway` is the service of that name when it is on the machine's
  network; anything else is no service. Then a loopback address (`localhost`, `127.…`, `::1`, `0.0.0.0`): the asker, and every service on its network (`network_mode` of a service or container of the
  file, followed to its end); open on the machine's network, on that of a container outside the file, or beside a service whose mode isn't known. Then every service that has it as its name,
  `container_name`, `hostname` or an alias, or is linked under it: all of them count. Open when there is none, when a link leads out of the file, when the asker is on the machine's network, and while any
  name, alias or link in question isn't known. A number is nobody's.
- **After the cut** the proxies of other models stay and their engines are gone. A file is cut only when every address in it was somebody's, so the list of a cut one is whole (`sees all after the cut`).
- **A backend's address** is read by a URL parser that repairs nothing: its host, so `engine` in `http://a@engine:8000` and in `http://proxy:8000@engine:8000`. The scheme and
  the host are read in any case, and the host without one dot at its end, as a client asks for it and Docker answers. No service is named by one without a
  host (`http://:8000`, `http://engine@`), with a number or an IPv6 address, a `%` in its host, a broken port, a space or two dots at its end. On the path, that is ambiguous.
- **A host that ends in a dot** is refused before nginx's text is read: nginx drops the dot, so another server could take it than a comparison finds.
- **The cut to one model** takes out other vendors' model servers, but never one that ends the encryption, has control of the machine or `SYS_ADMIN`,
  holds dstack's socket, or reads the logs. The nvidia runtime with devices is no reason to stay: every engine has it. **Nothing is cut** when the list of who sees plaintext is open, or unless a model server or a backend that stays has the requested
  model: as a word of its flags (before a `=`, as in `--lora-paths name=place`), or as its label `nearai.otel.model`. Its own engine could be the one under a name the vendor table doesn't know.
- **What a build ends on**: its last `FROM`, when that has a digest. Nothing when a line above the first instruction is a directive
  (`# word=value`), an empty line stands in a continued line, a `<<` isn't a plain `<<WORD` of a `RUN`, `COPY` or `ADD`, or a text it begins never ends. A text ends at its word alone, not indented.
- **A digest beside a `build:`** proves nothing: Docker runs what it builds. The image is no digest-pinned one, it is listed as it is written with the images
  that have no digest, and the service's image on a path is unknown.

## Judging a change

`Package.swift` has the commands. Two seeds of 20 000 files that nobody has used, without a change between them, with `DIFFERENCES: 0`; then
`make_cases.py`, and the new `cases.json` in both apps. A difference is closed by a refusal, never by an exception in `compare.py`.

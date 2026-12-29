# Changelog

Changes to the teemoon iPhone app, one section per public release, newest first. The date is that of the release commit on public `main`. Older sections state only what their GitHub release notes and audit pages say.

## 1.3.1 (78) — 2026-12-29

fixed

- near.ai's GLM 5.3 flash was blocked though nothing was wrong: teemoon read an outdated second copy of the enclave's log.

### Fixed

- near.ai's GLM 5.3 flash was blocked though nothing was wrong: teemoon read an outdated second copy of the enclave's log. teemoon now reads the copy that replays exactly to the value the enclave's hardware signed, takes every fact from it, and blocks sending if no copy does, or if the two copies say something different where both have an entry. The other copy may be shorter or longer, and nothing is read from it.

### Known limits

- near.ai sends the log twice, and only one of the two may be outdated for teemoon to go on. If the outdated one is the report's own `event_log`, the check in near.ai's SDK, which reads that one, still refuses the enclave and sending stays blocked.
- near.ai may still answer that GLM 5.3 flash is busy. teemoon no longer blocks it, but only near.ai can fix that. DeepSeek V4.1 Flash 1214 on near.ai works.

## 1.3.0 (77) — 2026-12-28

teemoon 1.3.0 adds Claude and AMD enclave checks.

- verify and use near.ai models on AMD hardware, e.g. DeepSeek V4.1 Flash 1214 and Kimi K3.1 Pro
- supports Anthropic Messages API
- autodetect API keys and providers from pasted text for easier key import
- alpha: a layout for iPhone Duo. it works, but expect rough edges.

before you update

- needs iOS 26. older iPhones stay on 1.2.1.

fixed

- in 1.2.1, several keys pasted on one line into one provider's form were saved as one key and sent to that provider. if you did that, replace those keys.

known limits

- a reply with a wrong signature turns the lock red but doesn't block the next message yet.

### Added

- near.ai models on AMD hardware. DeepSeek V4.1 Flash 1214, Kimi K3.1 Pro and their abliterated variants run in AMD SEV-SNP enclaves, which earlier versions could not check, so sending was blocked. teemoon now checks each of these enclaves: its hardware report against AMD's certificate chain and revocation list, a minimum firmware level, the key your chat is sealed to, the request's nonce, and the launch record for the code it runs. When every check passes, the chat reads verified. Intel TDX models are checked as before.
- One limit, stated in the trust screen's expert view on a "key service" row: near.ai's AMD hardware report doesn't name the key service, so teemoon can't confirm which one gave the enclave its key. If near.ai's enclaves for one model name different key services, or only some name one, sending is blocked.
- If AMD's key server can't be reached and no valid certificate for the chip is kept on the phone, sending is blocked and the trust screen says so. There is no "send anyway". Certificates are kept on the phone after a report verifies with them, and AMD's revocation list until its own end date.
- Privacy: to check a model running on AMD hardware, teemoon asks AMD's key server (kdsintf.amd.com) for that chip's certificate. The request names the chip, not you or your chat. A model on Intel hardware causes no request to AMD.
- Anthropic's Messages API, with your own key. Add an Anthropic key, or a custom server at any address ending /messages, and teemoon talks to it in Anthropic's own format, with the provider's live model list and web search. It is plain TLS: never labelled end-to-end encrypted, attested or verified, near.ai's /v1/messages included.
- A custom server needs only an address and a key: teemoon finds out whether it speaks chat completions or Messages, and in which header it takes the key. "advanced" shows what was found and lets you choose.
- Autodetect keys: paste a key, or any text containing keys, like a .env file. teemoon finds each provider from the key's name or prefix, and you choose the model each one starts with.
- Alpha: a layout for iPhone Duo. On the unfolded screen the chats list sits beside the open chat. It works, but expect rough edges.

### Changed

- 1.3.0 needs iOS 26. Older iPhones stay on 1.2.1.
- Building teemoon from source needs Xcode 27 or newer.
- New setups start on newer models: near.ai on DeepSeek V4.1 Flash 1214, Fireworks on Kimi K3, NVIDIA on Nemotron 3.5 Lightning. A saved setup keeps its model.
- One window: the app no longer opens a second one on an unfolded iPhone.
- When near.ai is busy, teemoon waits and sends your message again: up to four times, waiting no more than 20 seconds in all, checking and sealing it afresh each time.
- When AMD's or Intel's service is busy or out of reach, teemoon says that, not that verification failed. Sending stays blocked. The exception: when Intel can't be reached for the model host's own quote only, teemoon asks first, with "send anyway".
- A reply you stopped before its first word has a retry.
- A reply you sent with "send anyway" while a check hadn't finished says so under it. "Failed its check" is said only when a check really failed.
- "Nothing was sent" is said only when nothing left the phone.
- Re-verify shows what it did. While it runs the trust screen reads "checking again…"; after a failure it reads "tried again <time> · same result", or the new reason. It asks near.ai again every time, on a new connection.
- A held send names one check: the trust screen's header and the step under "your message" say the same sentence.
- The chats list sorts by last activity: a message you send, or a reply that arrives (complete or cut off), moves the chat to the top. Opening or renaming a chat doesn't. Chats from before this version take their newest message's time, once.
- The proof of who built an image is kept on the phone and checked again, so GitHub is asked far less.
- Privacy: to check who built near.ai's images, teemoon asks sigstore's server (tuf-repo-cdn.sigstore.dev) for the keys it uses now. It can see your IP address, the time and which version of the keys your phone has, not you, your chat or the image. It is asked about once a week, only when a near.ai image's signature is about to be checked.

### Security

- near.ai's gateway gets your API key only once its attestation has verified. The reports are asked for without it. So is the enclave list, unless this phone verified the gateway in the last hour or near.ai wants the key for the list, and then the key goes on a connection pinned to the gateway that verified. The exceptions are in ATTESTATION.md.
- A running file that doesn't match near.ai's action log blocks the send even when no hardware confirms that log. It is worded as unconfirmed, not as a failure, and offers "retry check" or "don't send", never "send anyway".
- A mismatch found once is remembered for that provider and model, across a refresh, a relaunch and a switch away and back. Only a whole comparison as strong as the finding ends it.
- Which services handle a near.ai chat is read from near.ai's attested nginx configuration by nginx's own rules. When teemoon isn't sure, it says that it couldn't trace the path.
- The script you can copy from the trust screen, to check near.ai on your own computer, asks for near.ai's attestation reports without your API key.

### Fixed

- A finished reply ends by itself, even when the server leaves the connection open.
- Words already shown stay when the reply then fails or the connection breaks. It ends as one cut short. A part of a sealed reply that doesn't decrypt is never shown, and usually none of that reply is kept.
- A verified near.ai chat no longer stays "a reply didn't check out" until the app is relaunched.
- A deleted chat leaves the list when you confirm. If the delete fails, the chat comes back with "couldn't delete this chat".
- The status chip above a reply keeps its text inside its shape at every text size.
- A reply's first words no longer jump when the answer takes over from the reasoning.
- A model whose enclaves send no report teemoon can check says so, instead of "failed verification".

[`v1.3.0`](https://github.com/teemoonai/teemoon-ios/tree/v1.3.0) · [GitHub release](https://github.com/teemoonai/teemoon-ios/releases/tag/v1.3.0) · [audits](https://github.com/teemoonai/audits/tree/main/client/teemoon-ios)

## 1.2.1 (74) — 2026-12-17

### Added
- Settings ends with a version line, "teemoon 1.2.1 (74)". A long press copies it.
- The near.ai incident card on the trust screen has an X. It hides the card for that incident on this device; the card comes back when near.ai updates the incident. The X is display only: the incident stays listed in the expert view, and the one-time sheet, the locks and the send checks never read it.
- At the end of a chat, a tap on the theme's character opens the theme row, and the row stays open: a tap on a theme applies it and closes the row; a tap on the current theme, or anywhere else, only closes it. Scrolled back, a tap still jumps to the latest message. The long press is unchanged. VoiceOver reads each theme as a button, and escape closes the row.
- Saving a key says more. A key the provider accepts for an account with no credit (HTTP 402) is saved with "key saved, no credit". NVIDIA and Brave Answers have no free request that can tell a wrong key from a right one, so the save sends no request and the key is saved with "key saved, not checked"; the form's own connection check does send the key to the provider when it runs. A key the provider rejects is still not saved.
- A Brave key added in Settings → search re-asks the question that was waiting for web search, once, when Brave accepts the key: only if that chat is on screen, nothing is generating, and it is still the chat's latest question.
- Before a new on-device model download starts, teemoon checks the phone's free space against the bytes still to download plus 500 MB. With too little, the download doesn't start and the row says how much is needed and how much is free. When free space can't be read, the download starts as before.

### Security
- A review finding whose reach depends on which services handle the chat follows the chat's path through the enclave. On a traced path, such a page counts toward the lock and the trust screen's verdict only when it names a service on that path, the path runs its image, or a service on the path names another that runs that image or whose image can't be read; a page for services off the path no longer colours the lock. On an ambiguous path every running revision's page counts, as in 1.2.0, and on a path teemoon can't trace they count too; the audit row then reads "couldn't trace which services handle this chat on this node; a finding elsewhere on it may apply" instead of quoting a finding that may not apply. Such a finding is held as pending only while the trace is still running (1.2.1 audit, FIX 2).
- The path is read more closely: the engines a router names on its command line are steps on the path, each judged by its own revision's page; an engine the router's own file declares but the action log attributes to no revision makes the path ambiguous (an engine that file doesn't declare and the log doesn't attribute is not seen); and nginx's `server_name` is matched the way nginx matches it (exact name, then wildcard, then regex).
- A question waiting for web search, when the key is added in Settings, is re-asked only of the place it was asked of: the same provider, model and server address. If the place changed, the waiting question is dropped and sent nowhere. A key pasted in the chat's own setup card re-asks at once, of the place selected now.
- Web search you turned off stays off. Closing Settings checks a Brave key, turns search on and re-asks only when the key was added or changed during that visit; tapping into the key field and out with the key unchanged sends nothing to Brave.
- When Intel's collateral fails verification, the cached copy is dropped, so "retry verification" asks Intel again. In 1.2.0 the cached copy was reused and the failure repeated until the app was relaunched.
- Intel's collateral (TCB info, QE identity and the two CRLs) and NVIDIA's key set are kept on the device across launches, in protected files out of backups. Both are public. Intel's collateral is signed; NVIDIA's key set is not, it is what NVIDIA's server returned over TLS. A kept copy only saves the download: dcap-qvl checks every signature and the validity window on each use, and NVIDIA's token is still verified against the key. Collateral is never used past the earliest "next update" its signed contents name; NVIDIA's key set is kept for at most an hour and not across a restart; a clock set back to before the download ends it, a smaller set-back does not. Deleting the last near.ai place deletes both files; a download already running then can write its file again.
- When the model node's own report can't be fetched, the send is blocked as an outage with "retry verification" or "don't send". The reason reads "couldn't reach the attestation server.", unless a reason that ranks above it, such as the model node's TLS line, shows instead; in 1.2.0 it read as "this enclave isn't on near.ai's list". A report that arrives and names no listed enclave still blocks as before.
- The block a turn leaves when it went out unsealed belongs to the record it was sent under: a new record clears it and that record's own checks gate the next send. A failed refetch keeps the block.

### Changed
- near.ai's checks start earlier and run side by side:
  - the requests to Intel go out together (the root CRL right after the QE identity that names it) instead of one after another;
  - the list of enclaves is asked as soon as the model's key arrives, beside the gateway and GPU requests;
  - the model node's TLS probe starts with the attestation fetch;
  - returning to the app, or sharing into it, refetches a stale record then, not at the next send;
  - a launch reads the kept Intel and NVIDIA data instead of downloading it (see Security).
- near.ai's incident notice is information only. It no longer turns the title lock or the trust screen's verdict orange, read or unread, open or closed; a verified lock takes the colour of the trust screen's verdict. The sheet, the card, the divider and the chats filter are unchanged.
- Warning marks (the incident triangle, the title lock, the trust screen's verdict mark) are one orange in every theme.
- Themes that were never offered, their art and fonts, and unreferenced code are deleted. Nothing visible changes.
- Fireworks prices are re-read (2026-12-16): one new serverless model is priced.
- List prices for custom first-party endpoints are refreshed (2026-12-16).

### Fixed
- An on-device model with no network and no Brave key no longer shows the Brave key setup card in the middle of an answer.
- The composer's + and chips sit at the left whatever the model name's length; a short name no longer spreads them across the row.
- Turning developer mode off no longer leaves an empty gap where the last-request card was.
- Retrying a question that has photos, on a model that can't read images, is refused before the request goes out: the question and its photos stay, and so does a finished old reply (an interrupted, failed or empty one is replaced).
- The theme's character and pattern, hidden while a trust screen is up, come back when the last trust screen closes and only then; nested sheets, a swipe-dismiss or a double dismiss no longer leave the count wrong.
- A chat whose first reply was sent before the checks were clear gets its title at the next reply that is clear in the same launch, instead of never.
- The verified lock on a chat's title draws the trust screen's colour in every state, and grey when the verdict is neutral.

### Tests
- The UI walkthrough is one light and one dark tour instead of twelve.
- A test pins one of the two mutants the 1.2.0 audit left alive. The code under the other is gone, since the incident no longer reaches the lock, and a test pins that it stays out.
- Hosted unit tests ask no live host: near.ai's directory, record fetch, TLS probe and tier list are injected, and the on-device model pins are checked against a committed fixture.
- The iOS 27 background-task call is compiled only by Swift 6.4 or newer; Xcode 26 (Swift 6.3), which the public test workflow's runner ships, skips it.

[`v1.2.1`](https://github.com/teemoonai/teemoon-ios/tree/v1.2.1) · [GitHub release](https://github.com/teemoonai/teemoon-ios/releases/tag/v1.2.1) · [audits](https://github.com/teemoonai/audits/tree/main/client/teemoon-ios)

## 1.2.0 (73) — 2026-12-10

### Added
- Themes. Settings → appearance opens on a grid of 7 themes, each drawn as a small chat; a tap applies one. A theme sets the colours, the background pattern, the fonts and the character: teemoon's moon, mochi's bunny, nap cat, pond's frog, slow sloth, axolotl and shiba. Every screen takes the theme except the trust screens.
- Each theme's character stands on the composer's top edge. A tap plays its reaction; a long press opens a row of the themes, and sliding along it previews each one, with a soft haptic tick per theme when haptics are on. Its idle motion rests after 4 s without a touch, scroll or reply. VoiceOver offers "next theme" and "previous theme".
- Light mode. Settings → appearance → mode is automatic (follows the phone), dark or light. Every theme has a light and a dark look.
- Jump to the latest message: scrolled back more than one screen, the theme's character becomes the jump; one tap glides to the end (a far jump snaps to a screen above the end first). Reduce Motion jumps at once. VoiceOver reads "jump to latest".
- Chat titles. After a new chat's first reply, the app asks the chat's own model for a short title, once, through the same send checks as a message: sealed when the chat is sealed, and never sent when that send would ask or block. Chats with an on-device model keep their first message as the title. Settings → chats → "generate chat titles" turns it off (on by default). A chat you renamed is never retitled; existing chats are not retitled.
- Rename a chat from its row's menu in the chats list, or with a long press on its title.
- near.ai's November incident (6–8 November 2026): the first time a near.ai chat opens, it shows a one-time sheet about the incident.
- Until that sheet has been read on this device, the lock on a near.ai chat's title is orange; while an incident is still open, it stays orange whether or not the sheet was read.
- The incident card stays on the trust screen, and "show chats that may have been exposed" stays offered, until 30 days after the later of the incident's end and the day this device first loads the incident; after that the incident stays in the trust screen's expert view. The warning also shows on plain near.ai chats, such as Kimi K3. Which chats count is a plain type with its own shared fixtures (`conformance/exposure.json`, `exposurescope.json`, `incidentwarning.json`).
- A filter in the chats list, offered to near.ai users while a near.ai incident is published: "may have been exposed", with its count, shows only those chats, as a token in the search field; "delete these chats" deletes them after a confirm. The incident sheet's "show chats that may have been exposed" opens the list filtered, and a marked chat has a divider after the last message that may have been exposed. The filter marks only end-to-end encrypted messages sent in the window, since teemoon can't tell which unencrypted messages were sent.
- The trust screen's everyday view leads with one ladder and a status line; its sealing step names the encryption version the request used ("…using near.ai's encryption (v4)."). The expert view keeps 1.1.1's layout, adds a line "encryption · near.ai E2EE v4", and adds a card for a near.ai incident on the chat, after the chain.
- The lock on a sealed chat's title follows the trust screen's verdict: green only when the trust screen shows the chat verified; orange when it shows a warning, including a near.ai incident until its notice has been read on this device and always while an incident is open; red when a check failed.
- On iOS 26 a cloud reply keeps going when you switch apps (`BGContinuedProcessingTask`).

### Security
- Sealed near.ai messages use near.ai's E2EE v4: the whole request body goes in one padded envelope sealed to the model's enclave key and bound to the reply key, the path and the model; each reply is keyed from that request's shared secret and bound to its nonce. A reply that doesn't open, a stream without its authenticated end, or a plaintext chunk fails the turn. The request names the model id the enclave's attestation answered with. No answer from the server makes the app send a request again under an older version or in plaintext: an "unsupported encryption version" answer fails the turn like any other error, and the next send is v4 again.
- near.ai's gateway: its TLS key must be the one its verified quote's `report_data` commits to, and a key that doesn't match blocks the send; a gateway quote that doesn't verify gives no pin, so a sealed send asks first. Its boot log, when it serves one, must replay to its quote, and a mismatch blocks; a gateway that serves no boot log passes. Sealed near.ai requests (the chat, its title and the signature fetch) go over a connection pinned to that attested key, on top of the system's certificate and hostname checks; a connection outside the pin sends nothing. When near.ai returns no gateway evidence, a sealed send asks first; "send anyway" then sends it sealed over ordinary TLS, not pinned.
- The send gate follows near.ai's SDK rule: the enclave the app read must be one near.ai lists, else the send is blocked; its own boot log missing blocks, as a listed copy's does; instance ids come from the replayed boot log, never the unsigned `info.instance_id`.
- Fewer things block a send than in 1.1.1. Image provenance (tracing the enclave's image digests to published Sigstore signatures) is information only: a digest that doesn't trace, or a lookup that couldn't run, shows on the trust screen and never blocks, asks or holds a send. An enclave with no compose-manager quote passes; in 1.1.1 a listed one asked first. Still blocking: an action log its compose-manager quote contradicts, a boot log that contradicts the quote or is missing, and a running compose file or model recipe that doesn't hash to the pin in the action log. That file comparison runs after the hardware and key checks and never holds a send; a mismatch it finds after a send blocks the next one.
- A key near.ai rejects: checked once on save, and a rejected key is not stored; rejected during the enclave checks, the ask is "fix key" or "don't send", never "retry". After a fetch that couldn't reach near.ai, the send and the composer's ask ask near.ai again first, so a rejected key always gets the fix-key ask; a fetch that failed as unavailable is asked again when you return to the app or the network comes back.
- The trust screen's time line reads "checked …" instead of "verified …", and a shared report is labelled verified only when every check passed.
- The 1.1.1 audit's remaining findings:
  - the list of near.ai models you have sent sealed messages to lives in the app's protected store, out of device backups (B1);
  - the system prompt lives in a protected file excluded from backups, moved out of the app's preferences on first launch (B2);
  - a source row opens only http(s) links (B3);
  - the enclave-launcher lookup runs on a session with no cookies and a 160-request budget (B4);
  - a saved model list is named by its server and is removed with its key (B5);
  - the 1.0.6 copy of the chat store is deleted only on evidence that the move finished; a doubtful one goes after the moved store opened on 3 launches (B6);
  - a store count waits out a lock instead of reading it as an unreadable store; tests now pin three of the six behaviours the 1.1.0 audit found unpinned (S05, S13, B05) (B7);
  - chat search logs an error's type, never its text (B12);
  - a sealed request body's top-level keys are an allow-list; numeric sampling keys must be numbers, and `tool_choice` only `auto` or `none` (B14);
  - an action log's commit and file path are checked before any raw GitHub URL is built, for the fetch, the display links and the generated verify script (B15).

### Changed
- The 1.1.x accent colours are replaced by the themes; a saved accent colour opens on the nearest theme.
- A chat without a generated or chosen title shows its first message's text, else "image"; never blank. Chats search matches the title a row shows.
- The composer's placeholder reads "ask anything".
- A near.ai place set to a model near.ai retired moves to that model's successor when near.ai serves it, else to another served model, and the app says so.
- The where chip and the reasoning bar name the level the request sends.
- "retry verification" joins a check already running instead of starting a second; a failed fetch never leaves the sealed step spinning; near.ai's checks stay listed when the fetch failed, each reading "couldn't check".
- Fireworks prices are re-read (2026-12-09): five new serverless models are priced, and existing rates are unchanged.
- List prices for custom first-party endpoints are refreshed.

### Fixed
- The last reply's first and last lines are no longer clipped when its height is first measured short.
- The incident sheet's dates never break across lines.
- A zoomed photo pans, and a double tap zooms to the point tapped.
- A single `~` in a reply is text; only `~~` strikes through.
- Passwords no longer offers to save or fill the Brave search key.

### Known issues
- An enclave near.ai's key service admits but near.ai doesn't list is not checked. Which enclaves get the key is decided by near.ai's key service, which the app can't check today.
- xAI retired `grok-build-0.1`. A Grok place still set to it fails every send with "Grok endpoint not found … check the server address"; pick another Grok model. The clearer message did not make 1.2.0.
- Three of the six behaviours the 1.1.0 audit found unpinned still have no reliable test (S09, A01, B04).
- near.ai's attestation requests (the gateway's, the model's and the model's direct host), its list of enclaves, its model list, the key check when you save a key, and the reply-signature fetch when no gateway key was attested carry the API key to near.ai over ordinary TLS, outside the pin.

[`v1.2.0`](https://github.com/teemoonai/teemoon-ios/tree/v1.2.0) · [GitHub release](https://github.com/teemoonai/teemoon-ios/releases/tag/v1.2.0) · [audits](https://github.com/teemoonai/audits/tree/main/client/teemoon-ios)

## 1.1.1 (65) — 2026-11-21

### Security
- Every model enclave near.ai lists for a model holds the key a sealed message goes to, and each is now checked before a message is sealed to it: its quote with Intel (DCAP: the quote's chain, collateral and TCB status), its GPU evidence with NVIDIA, its compose manager's action log and its boot log. A listed enclave that fails blocks the send; one that couldn't be checked asks first. The trust screen's "reviewed" row now covers what every listed enclave runs. This fixes the 1.1.0 MEDIUM for the enclaves near.ai lists.
- The on-device quote check requires the quote's signing key to be vouched for by Intel's TD Quoting Enclave (its report signed by the PCK certificate and committing to the key), so a quote signed by a key it carries itself is refused even when Intel's service can't be reached.
- Enclaves listed under one key must hold that key and name one key service; one that holds another key or names another key service blocks the send.
- The request for near.ai's list of enclaves is cancelled with the check that asked for it and capped in size.
- A near.ai model you have sent sealed messages to asks before its first message goes out without end-to-end encryption, if near.ai's model list moves it off its enclaves (the 1.1.0 LOW). Only that ask's own "send without encryption" answers it; a "send anyway" on another ask leaves the model asking.
- The files the enclave checks fetch from GitHub are capped per enclave; past the cap a file reads as couldn't be checked, never as checked.
- A model key with no readable quote behind it blocks the send instead of offering "send anyway" (the 1.1.0 LOW).

### Changed
- The trust screens no longer say only the model can read the chat, that the key was made in or never leaves one chip, or that no one else can read it: near.ai's key service decides which secure enclaves hold the key, and teemoon says whether it checked every enclave near.ai listed, couldn't load the list, is still checking, couldn't finish, or found one that failed.
- "send unencrypted" is now "send without encryption".
- near.ai's descriptions say "open models in secure enclaves, checked on your phone" and that chats are sealed to the model's enclave key for its attested models; the glossary says the operator can't read the enclave's memory from outside and points to the published reviews for what the software inside does; the plain-TLS line says messages go to near.ai's gateway over ordinary TLS, not sealed to the model.
- After you send, the transcript scrolls your message to the top over 0.4 s instead of 0.25 s.
- List prices for custom first-party endpoints are refreshed.

### Fixed
- A model reply with a stray `</tool_call>` before a `<tool_call>` no longer crashes the app.
- The shared test fixtures (`conformance/`) and `docs/DATA_MODEL.md` are in the public tree, so the unit tests run from a public clone.

### Known issues
- An enclave near.ai's key service admits but near.ai doesn't list is not checked. Which enclaves get the key is decided by near.ai's key service, which the app can't check today.
- The list of near.ai models you have sent sealed messages to is kept in the app's preferences, which device backups include; it moves to protected storage in 1.1.2.
- xAI retired `grok-build-0.1`. A Grok place still set to it fails every send with "Grok endpoint not found … check the server address"; pick another Grok model. A clearer message is planned for 1.1.2.
- Planned for 1.1.2: the system prompt moves out of the app's preferences into protected storage, and the 1.1.0 audit's remaining LOW and INFO findings.

[`v1.1.1`](https://github.com/teemoonai/teemoon-ios/tree/v1.1.1) · [GitHub release](https://github.com/teemoonai/teemoon-ios/releases/tag/v1.1.1) · [audits](https://github.com/teemoonai/audits/tree/main/client/teemoon-ios)

## 1.1.0 (62) — 2026-11-17

### Added
- Images: attach from Photos, take one in teemoon, paste, or share one from any app; Wuffs decodes JPEG, PNG and GIF, and every image is re-encoded with no location or camera metadata.
- Gemma on the phone reads images when the phone has the memory free.
- near.ai Private Chat import: settings → chats → "import from near.ai", images stored in the export included.

### Changed
- The composer is one panel; text size follows Dynamic Type; a stopped or cut-short reply says so after the chat is reopened.

### Fixed
- Your chats stay where 1.0.6 kept them, and streaming code and thinking blocks render without flicker.

### Security
- Fixed the 1.0.6 MEDIUM: under unpublished-only provenance the send gate allowed a recipe-hash mismatch; it now blocks.
- A sealed request never asks for a plaintext reply field, near.ai image parts are sealed with the text, and a turn that started attestable never leaves unsealed.

### Known issues
- MEDIUM, found after release (audit addendum 2026-11-19, mechanism present at 1.0.6): the app verifies only the first listed near.ai model enclave, but every enclave near.ai's key service admits under the app id holds the same key, so a sealed message can be opened by enclaves the app did not verify. Fixed in 1.1.1 for the enclaves near.ai lists.
- Two LOWs accepted for 1.1.0: a model key with no quote behind it gets the "send anyway" ask (fixed in 1.1.1), and near.ai's model list can move a sealed model to plain TLS with no ask (fixed in 1.1.1).
- `conformance/` and `docs/` are not in the public tree, so tests that load them fail from a public clone and public CI is red. Fixed in 1.1.1.

[`v1.1.0`](https://github.com/teemoonai/teemoon-ios/tree/v1.1.0) · [GitHub release](https://github.com/teemoonai/teemoon-ios/releases/tag/v1.1.0) · [audit v1.1.0-6c5f7a2](https://github.com/teemoonai/audits/blob/main/client/teemoon-ios/v1.1.0-6c5f7a2.md) · [full 1.1.0 detail](docs/releases/1.1.0.md)

## 1.0.6 (60) — 2026-10-23

### Changed
- Reasoning defaults to low: up to 11× faster first token (near.ai GLM 5.3 Flash 14.6 s → 1.3 s, Fireworks 5×); long-press a reply and tap think harder for hard problems.

### Fixed
- Caching: Fireworks GLM 5.3 Flash reused ~0% of earlier input, now up to 90% per message (it varies).
- Deleted chats stay deleted.

### Security
- near.ai reply signatures are checked against the attested model's key.
- NVIDIA GPU tokens and TLS quotes are verified.

### Known issues
- MEDIUM (audit addendum 2026-11-06): under unpublished-only provenance the send gate allowed a recipe-hash mismatch. Fixed in 1.1.0.
- Two LOWs (audit addendum): the chip could read "verified" while checks were in flight, and a previous record's provenance verdict could carry over. Fixed in 1.1.0.
- MEDIUM (audit addendum 2026-11-19): the app verifies only the first listed near.ai model enclave, and the listed enclaves share one key. Open in 1.1.0.
- Two LOWs first recorded by the 1.1.0 audit are present here: near.ai's model list can move a sealed model to plain TLS with no ask, and a model key with no quote behind it gets the 'send anyway' ask.

[`v1.0.6`](https://github.com/teemoonai/teemoon-ios/tree/v1.0.6) · [GitHub release](https://github.com/teemoonai/teemoon-ios/releases/tag/v1.0.6) · [audit v1.0.6-ab64f15](https://github.com/teemoonai/audits/blob/main/client/teemoon-ios/v1.0.6-ab64f15.md) · [build audit tf-1.0.6-60-06cd6f6](https://github.com/teemoonai/audits/blob/main/client/teemoon-ios/tf-1.0.6-60-06cd6f6.md)

## 1.0.5 (43) — 2026-10-15

### Added
- An on-device answer cut short when you leave the app is asked again when you come back.
- Developer mode shows on-device speed: how fast the model reads your message and how fast it writes.

### Changed
- Fireworks uses Kimi K3: new setups start on it, and a saved Kimi K2.6 setup moves to it and shows the new price.

### Fixed
- "turn off & retry" retries without web search.
- Sending scrolls in one motion.
- An address that only looks local is no longer treated as your machine.

### Security
- A relayed near.ai model no longer shows as end-to-end encrypted while the model list loads.

[`v1.0.5`](https://github.com/teemoonai/teemoon-ios/tree/v1.0.5) · [GitHub release](https://github.com/teemoonai/teemoon-ios/releases/tag/v1.0.5) · [audit v1.0.5-304d6bd](https://github.com/teemoonai/audits/blob/main/client/teemoon-ios/v1.0.5-304d6bd.md) · [build audit tf-1.0.5-43-705764b](https://github.com/teemoonai/audits/blob/main/client/teemoon-ios/tf-1.0.5-43-705764b.md)

## 1.0.4 (38) — 2026-09-19

### Added
- New providers: OpenRouter (hundreds of models, one key) and NVIDIA (free hosted tier).
- First run walks through setup and lands you in the composer.

### Changed
- Model lists come from each provider, live, with prices, in one browser across all of them.
- Gemma on the phone streams about twice as fast and loads in the background.
- near.ai's enclave hosts come from near.ai's live directory.

### Fixed
- Retired near.ai models heal to GLM-5.3 Flash.
- The web-search offer no longer leaves gaps, and rejected keys say so.

### Security
- A near.ai model with no published enclave host asks before sending instead of sending in the clear.

[`v1.0.4`](https://github.com/teemoonai/teemoon-ios/tree/v1.0.4) · [GitHub release](https://github.com/teemoonai/teemoon-ios/releases/tag/v1.0.4) · [audit v1.0.4-3abe3e2](https://github.com/teemoonai/audits/blob/main/client/teemoon-ios/v1.0.4-3abe3e2.md)

## 1.0.3 (35) — 2026-09-11

### Security
- Authenticated requests no longer land in the shared URL cache, where a provider key could be read back from the app's Cache.db (MEDIUM, present since 1.0, found by the 1.0.2 audit's runtime pass).
- The shared cache is replaced with a zero-capacity one before any session exists, and the cache earlier builds wrote is emptied on first launch.

This build is the 1.0.2 code plus the fix above.

[`v1.0.3`](https://github.com/teemoonai/teemoon-ios/tree/v1.0.3) · [GitHub release](https://github.com/teemoonai/teemoon-ios/releases/tag/v1.0.3) · [audit v1.0.3-7edcb55](https://github.com/teemoonai/audits/blob/main/client/teemoon-ios/v1.0.3-7edcb55.md)

## 1.0.2 (33) — 2026-09-09

### Added
- Models download in the background, survive the app being closed, and resume where they stopped.
- A download paused off wi-fi waits for wi-fi and says so; mobile data is used only when you choose it.

### Changed
- Adding a cloud key is two steps: pick the provider, then its key.
- A setup without its key can't be sent to, and the row says what it needs; the picker names the recommended model.

### Fixed
- The transcript no longer shifts or opens a blank band as a reply lands.
- On-device replies stop cleanly, and a reply cut off by leaving the app resumes when you return.
- A download whose link expired starts over on its own.
- One failed verification leg no longer discards another leg's success.

### Known issues
- MEDIUM: a provider key could be read back from the shared URL cache on disk (present since 1.0). Fixed in 1.0.3.

[`v1.0.2`](https://github.com/teemoonai/teemoon-ios/tree/v1.0.2) · [GitHub release](https://github.com/teemoonai/teemoon-ios/releases/tag/v1.0.2) · [audit v1.0.2-21d534e](https://github.com/teemoonai/audits/blob/main/client/teemoon-ios/v1.0.2-21d534e.md)

## 1.0.1 (26) — 2026-09-01

### Changed
- The whole client is open source.
- Long chats stream and scroll smoothly.
- The everyday proof shows what each audit found, not just that one exists.
- Web search sends the model facts, not raw page markup.

### Fixed
- Alert buttons match teemoon orange.

### Known issues
- MEDIUM: a provider key could be read back from the shared URL cache on disk. Fixed in 1.0.3.

[`v1.0.1`](https://github.com/teemoonai/teemoon-ios/tree/v1.0.1) · [GitHub release](https://github.com/teemoonai/teemoon-ios/releases/tag/v1.0.1) · [audit v1.0.1-0dfad8b](https://github.com/teemoonai/audits/blob/main/client/teemoon-ios/v1.0.1-0dfad8b.md)

## 1.0 — 2026-08-31

The first public release of the source, under AGPL-3.0. This commit was cut from the tree that became 1.0.1 (26); the reviewed App Store 1.0 (25) build was not published separately.

### Added
- On-device Gemma 4 via LiteRT-LM, with weights SHA-256 verified before they can run; your own llama.cpp, ollama or LM Studio machine; bring-your-own-key cloud providers.
- End-to-end encryption into near.ai's attested enclaves, verified on the phone: Intel TDX quote with DCAP, NVIDIA GPU evidence, key bound to the enclave's quote, TLS attestation.
- Enclave images are traced to published near.ai source where near.ai publishes a signed build record, with per-model audits, an everyday proof view and an expert view.
- As the 1.0 release notes said: a failed check blocks sending rather than warning, and each reply's signature is checked. Later audits found limits; see Security and Known issues under 1.0.4, 1.0.6 and 1.1.0.
- Web search through Brave with inline citations, and search over your own chat history.
- No account, no analytics; keys in the iOS Keychain; chats stay on the device with versioned schema migrations.

### Known issues
- Anthropic keys are not supported directly; end-to-end encryption applies only to near.ai; iPhone only, iOS 18.6 or later.
- MEDIUM: a provider key could be read back from the shared URL cache on disk. Fixed in 1.0.3.

[`v1.0.0`](https://github.com/teemoonai/teemoon-ios/tree/v1.0.0) · [GitHub release](https://github.com/teemoonai/teemoon-ios/releases/tag/v1.0.0) · [audit v1.0.0-2d9e206](https://github.com/teemoonai/audits/blob/main/client/teemoon-ios/v1.0.0-2d9e206.md)

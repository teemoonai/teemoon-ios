# Third-Party Notices

teemoon incorporates and builds upon third-party software. The notices below are
preserved to satisfy the license terms of that software. The project as a whole is
licensed under the GNU AGPL-3.0 (see [`LICENSE`](LICENSE)); the notices here cover
portions that originate from, or remain governed by, the licenses of their upstream
authors. MIT and Apache-2.0 are one-way compatible with AGPL-3.0, so those components
may be distributed as part of this AGPL-3.0 work while their original notices ride
along.

---

## fullmoon (original project base)

teemoon began as a fork of **fullmoon** (an iOS app for running local language
models), originally published under the MIT License. Substantial user-facing design
and portions of the original codebase are derived from fullmoon, so its copyright and
permission notice are preserved below as MIT requires. teemoon has since been
substantially rewritten and relicensed to AGPL-3.0 for the parts authored by ringzero
ventures llc.

- Upstream: fullmoon by Mainframe Computer, Inc. (https://github.com/mainframecomputer/fullmoon-ios)

```
MIT License

Copyright (c) 2024 Mainframe Computer, Inc.

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
```

---

## Bundled dependencies

teemoon depends on additional open-source packages (via Swift Package Manager and
vendored sources) under MIT and Apache-2.0 licenses — all one-way compatible with
AGPL-3.0. Each dependency retains its own license within its source or package
metadata; see the resolved package manifests, `Vendor/*/LICENSE`, and
`Packages/*/LICENSE` for the per-dependency terms.

---

## Yams, with libyaml

The app reads near.ai's Compose files with **Yams** 6.4.1 (https://github.com/jpsim/Yams), pinned by exact version, and with the
copy of **libyaml** in it (https://github.com/yaml/libyaml). teemoon reads YAML with them and never writes any.

```
The MIT License (MIT)

Copyright (c) 2016 JP Simard.

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
```

libyaml:

```
Copyright (c) 2017-2020 Ingy döt Net
Copyright (c) 2006-2016 Kirill Simonov

Permission is hereby granted, free of charge, to any person obtaining a copy of
this software and associated documentation files (the "Software"), to deal in
the Software without restriction, including without limitation the rights to
use, copy, modify, merge, publish, distribute, sublicense, and/or sell copies
of the Software, and to permit persons to whom the Software is furnished to do
so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
```

---

## The readers inside near.ai's shared SDK

The SDK in [`Vendor/nearai-inference-sdk-mobile`](Vendor/nearai-inference-sdk-mobile) links Yams too, and swift-asn1; their licence texts are kept beside it.

| Package | Version | Copyright | Licence text |
|---|---|---|---|
| Yams, with libyaml | 6.4.1 | as above | MIT: [`yams.LICENSE`](Vendor/nearai-inference-sdk-mobile/licenses/yams.LICENSE), [`libyaml.LICENSE`](Vendor/nearai-inference-sdk-mobile/licenses/libyaml.LICENSE) |
| files of sigstore/root-signing, in the Sigstore package ([`NOTICE`](Vendor/nearai-inference-sdk-mobile/swift/Packages/SigstoreBundleVerification/NOTICE)) | | Copyright 2021 The Sigstore Authors | Apache-2.0: [`sigstore-root-signing.LICENSE`](Vendor/nearai-inference-sdk-mobile/licenses/sigstore-root-signing.LICENSE) |
| the structure of @freedomofpress/sigstore-browser's timestamp reader, written anew there | 0.3.1 | Copyright 2025 Giulio B and Sacha Servan-Schreiber; based on sigstore-js, Copyright 2023 The Sigstore Authors | Apache-2.0: [`sigstore-browser.LICENSE`](Vendor/nearai-inference-sdk-mobile/licenses/sigstore-browser.LICENSE) |
| swift-asn1 | 1.8.1 | Copyright 2022 The SwiftASN1 Project | Apache-2.0: [`swift-asn1.LICENSE`](Vendor/nearai-inference-sdk-mobile/licenses/swift-asn1.LICENSE), [`swift-asn1.NOTICE`](Vendor/nearai-inference-sdk-mobile/licenses/swift-asn1.NOTICE) |

---

## Key patterns and provider addresses

"autodetect keys" knows a provider by a key's name or first letters. Some of the key patterns are from **gitleaks**' public rules
(https://github.com/gitleaks/gitleaks); most of the providers' names and addresses are from **models.dev**
(https://github.com/sst/models.dev). Which entry is from which is in [`conformance/keyproviders.json`](conformance/keyproviders.json).
Neither project's code is in the app.

gitleaks:

```
MIT License

Copyright (c) 2019 Zachary Rice

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
```

models.dev:

```
MIT License

Copyright (c) 2025 models.dev

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
```

---

## Bundled fonts and art

The themes' fonts are bundled under the SIL Open Font License 1.1. Each font's licence text and source are in [`teemoon/Fonts/licenses/`](teemoon/Fonts/licenses/) (`SOURCES.txt` lists the upstream file and its checksum).

| Font | Files in `teemoon/Fonts/` | Copyright | Licence text |
|---|---|---|---|
| Mochiy Pop One | `mochiy_pop_one_regular.ttf` | Copyright 2020 The Mochiypop Project Authors (https://github.com/fontdasu/Mochiypop) | [`mochiy-pop-one-OFL.txt`](teemoon/Fonts/licenses/mochiy-pop-one-OFL.txt) |
| M PLUS Rounded 1c | `m_plus_rounded_1c_regular.ttf`, `m_plus_rounded_1c_medium.ttf`, `m_plus_rounded_1c_bold.ttf` | Copyright 2016 The Rounded M+ Project Authors | [`m-plus-rounded-1c-OFL.txt`](teemoon/Fonts/licenses/m-plus-rounded-1c-OFL.txt) |

Both are taken from the Google Fonts repository and subset to Latin; neither family declares a Reserved Font Name, so the subset files keep their names (OFL 1.1 condition 3). The fonts are bundled with the app and may be used, studied, modified and redistributed under the OFL; they may not be sold by themselves.

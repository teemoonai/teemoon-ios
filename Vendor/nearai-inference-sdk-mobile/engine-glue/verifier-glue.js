// The host glue between a JavaScript engine and NEAR AI's two verifier modules: V8 in Jetpack JavaScriptEngine on Android, `node` in the
// tests. iOS runs the modules in WasmKit (in-process); this file is platform-neutral so a later iOS engine could use it, byte for byte:
// it names no platform and assumes no web API (no
// crypto, TextEncoder, TextDecoder, timers, console, Buffer or atob). Everything the modules can reach is in this file: the alloc/run
// calling convention, six WASI functions, and the per-call limits. Pinned by SHA-256 by each host (VerifierGlue.kt on Android): the
// host hashes these bytes and evaluates that same text, or nothing. Evaluating it returns "verifier-glue-ready".
//
// The interface, on a frozen, non-writable globalThis.__verifier:
//   probe()                                                   -> "ok" | "no_webassembly" | "compile_failed" | "wrong_answer"
//                                                                synchronous and promise-free: it must work in the most restricted engine
//   load(kind, module)                                        -> Promise<envelope>   once per kind per isolate
//   call(kind, request, entropy, maxOutputBytes, maxMemoryPages) -> Promise<envelope>   a fresh wasm Instance per call
//   toBase64(bytes) -> string        fromBase64(string) -> Uint8Array (throws on anything but canonical, padded RFC 4648 base64)
//   faults                                                    the ten codes below, a frozen array
// kind is "snp" (snp-tdx-verifier.wasm: alloc/run, no imports) or "dcap" (dcap.wasm: a WASI command). module, request and entropy are
// byte inputs: an ArrayBuffer, a typed array, a base64 string, or a promise of one of those. entropy is null for "snp" and required for
// "dcap" (the bytes random_get hands out; never generated here). maxOutputBytes and maxMemoryPages are non-negative integers.
//
// How a host hands bytes over is the host's: Android evaluates `android.consumeNamedDataAsArrayBuffer("request:<n>")` as the argument
// (single-use named data, so request data never appears in evaluated source); a host that passes arguments to a function call (a web
// view's async call API, say) passes base64 strings. The glue treats both the same.
//
// Every load and call resolves to a JSON string, and never rejects:
//   {"ok":"<base64 of the reply bytes>"}
//   {"fail":"<code>","detail":"<text, at most 200 chars>"}
// The ten fault codes (faults): seven from load and call, three from probe:
//   exit | output_too_large | memory_limit | entropy_exhausted | unexpected_imports | bad_exports | trap
//   no_webassembly | compile_failed | wrong_answer
"use strict";
(function () {
  // (module (func (export "f") (result i32) i32.const 42)): 34 bytes. The probe compiles and runs it before any module bytes are
  // handed over: a V8 without a JIT has no WebAssembly at all, and the feature flag is not trusted to mean that wasm runs.
  const TINY = [0x00, 0x61, 0x73, 0x6d, 0x01, 0x00, 0x00, 0x00, 0x01, 0x05, 0x01, 0x60, 0x00, 0x01, 0x7f, 0x03, 0x02, 0x01, 0x00,
    0x07, 0x05, 0x01, 0x01, 0x66, 0x00, 0x00, 0x0a, 0x06, 0x01, 0x04, 0x00, 0x41, 0x2a, 0x0b];
  const PAGE = 65536;
  const WASI = "wasi_snapshot_preview1";
  // The six functions dcap.wasm imports, and all the WASI a module gets. The import object holds exactly these names, so no
  // other import can link: this list is the deny list.
  const WASI_FUNCTIONS = ["random_get", "environ_get", "environ_sizes_get", "fd_read", "fd_write", "proc_exit"];
  const SUCCESS = 0, BAD_DESCRIPTOR = 8, FAULT = 21, INVALID = 28;   // errno: EBADF, EFAULT, EINVAL
  const MAX_IOVECS = 1024;   // WASI's IOV_MAX

  const FAULTS = Object.freeze(["exit", "output_too_large", "memory_limit", "entropy_exhausted", "unexpected_imports", "bad_exports", "trap",
    "no_webassembly", "compile_failed", "wrong_answer"]);

  // One compiled module per kind, per isolate. A module is compiled once; every call gets a new Instance, so no guest memory,
  // global or table survives a call (upstream's rule: "each invocation owns a fresh Wasm instance and its linear memory").
  const modules = new Map();

  // RFC 4648 base64, standard alphabet, always padded. Written out here: an isolate has no atob, btoa or Buffer.
  const ALPHABET = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
  const DECODE = new Int16Array(128).fill(-1);
  for (let i = 0; i < 64; i++) DECODE[ALPHABET.charCodeAt(i)] = i;

  function toBase64(bytes) {
    if (!(bytes instanceof Uint8Array)) throw new TypeError("toBase64 takes a Uint8Array");
    const parts = [];
    for (let i = 0; i < bytes.length; i += 12288) {
      let s = "";
      const end = Math.min(i + 12288, bytes.length);
      for (let j = i; j < end; j += 3) {
        const a = bytes[j], b = j + 1 < end ? bytes[j + 1] : 0, c = j + 2 < end ? bytes[j + 2] : 0;
        s += ALPHABET[a >> 2] + ALPHABET[((a & 3) << 4) | (b >> 4)] +
          (j + 1 < end ? ALPHABET[((b & 15) << 2) | (c >> 6)] : "=") + (j + 2 < end ? ALPHABET[c & 63] : "=");
      }
      parts.push(s);
    }
    return parts.join("");
  }

  /** Canonical, padded base64 only: a length that is not a multiple of 4, a stray character or nonzero spare bits throws. */
  function fromBase64(text) {
    if (typeof text !== "string" || text.length % 4 !== 0) throw new TypeError("not padded base64");
    const pad = text.endsWith("==") ? 2 : text.endsWith("=") ? 1 : 0;
    const out = new Uint8Array(text.length / 4 * 3 - pad);
    // one sextet; "=" (61) reads as 0 only inside the final quad's padding
    function sextet(i, padFrom) {
      const ch = text.charCodeAt(i);
      if (i >= padFrom && ch === 61) return 0;
      const d = ch < 128 ? DECODE[ch] : -1;
      if (d < 0) throw new TypeError("not base64");
      return d;
    }
    const padFrom = text.length - pad;
    let at = 0;
    for (let i = 0; i < text.length; i += 4) {
      const n = (sextet(i, padFrom) << 18) | (sextet(i + 1, padFrom) << 12) | (sextet(i + 2, padFrom) << 6) | sextet(i + 3, padFrom);
      if (i + 4 === text.length && ((pad === 1 && (n & 0xff) !== 0) || (pad === 2 && (n & 0xffff) !== 0))) throw new TypeError("not canonical base64");
      out[at++] = n >> 16;
      if (at < out.length) out[at++] = (n >> 8) & 0xff;
      if (at < out.length) out[at++] = n & 0xff;
    }
    return out;
  }

  /** A byte input (see the header), awaited: a copy the guest's host functions own. */
  async function bytesOf(input, what) {
    const value = await input;
    if (typeof value === "string") {
      try { return fromBase64(value); } catch (e) { throw new Abort("trap", what + " is not base64"); }
    }
    if (value instanceof ArrayBuffer) return new Uint8Array(value.slice(0));
    if (ArrayBuffer.isView(value)) return new Uint8Array(value.buffer.slice(value.byteOffset, value.byteOffset + value.byteLength));
    throw new Abort("trap", what + " is not bytes");
  }

  function count(n) { return typeof n === "number" && Number.isSafeInteger(n) && n >= 0; }

  function describe(e) {
    try {
      return String(e instanceof Error ? e.name + ": " + e.message : e).slice(0, 200);
    } catch (_) {
      return "unprintable exception";
    }
  }

  /**
   * Names joined with ",", within the 200-character detail, whole names only: the ones that do not fit are counted in one last
   * "+N more", never cut mid-name (a clipped name read as an import the module does not have; security review, round 4).
   * Room for that count is kept as each name is added, so it always fits. A first name longer than the cap is counted too.
   */
  function namesWithin(names, max) {
    let out = "";
    for (let i = 0; i < names.length; i++) {
      const joined = out === "" ? names[i] : out + "," + names[i];
      const left = names.length - i - 1;
      const reserve = left > 0 ? ("," + "+" + left + " more").length : 0;
      if (joined.length + reserve > max) {
        const rest = "+" + (names.length - i) + " more";
        return out === "" ? rest : out + "," + rest;
      }
      out = joined;
    }
    return out;
  }

  const ok = (bytes) => JSON.stringify({ ok: toBase64(bytes) });
  const fail = (code, detail) => JSON.stringify({ fail: code, detail: describe(detail) });

  /** Ends a call from inside a host function with one of the codes above. Not an errno: the guest must not carry on. */
  function Abort(code, detail) { this.code = code; this.detail = detail; }
  /** proc_exit, unwinding the guest. */
  function Exit(code) { this.code = code; }

  function failFrom(e) {
    if (e instanceof Abort) return fail(e.code, e.detail);
    return fail("trap", e);
  }

  function kindOk(kind) { return kind === "snp" || kind === "dcap"; }

  /** The imports this kind may have, as "module.name": none for snp; for dcap only the six, each a function. */
  function unexpectedImports(kind, module) {
    return WebAssembly.Module.imports(module).filter((i) =>
      kind !== "dcap" || i.module !== WASI || i.kind !== "function" || WASI_FUNCTIONS.indexOf(i.name) < 0
    ).map((i) => i.module + "." + i.name);
  }

  /** The exports a kind needs: memory, plus alloc and run (snp) or _start (dcap). Extra exports are ignored, never called. */
  function missingExports(kind, module) {
    const have = {};
    for (const e of WebAssembly.Module.exports(module)) have[e.name] = e.kind;
    const need = kind === "snp" ? { memory: "memory", alloc: "function", run: "function" } : { memory: "memory", _start: "function" };
    return Object.keys(need).filter((name) => have[name] !== need[name]);
  }

  function probe() {
    if (typeof WebAssembly !== "object") return "no_webassembly";   // what a jitless V8 looks like
    try {
      return new WebAssembly.Instance(new WebAssembly.Module(new Uint8Array(TINY)), {}).exports.f() === 42 ? "ok" : "wrong_answer";
    } catch (e) {
      return "compile_failed";   // e.g. code generation refused by the embedder
    }
  }

  async function load(kind, input) {
    try {
      if (!kindOk(kind)) return fail("trap", "unknown module kind");
      const bytes = await bytesOf(input, "the module");
      if (modules.has(kind)) return fail("trap", "module already loaded");
      const module = new WebAssembly.Module(bytes);
      const unexpected = unexpectedImports(kind, module);
      if (unexpected.length > 0) return fail("unexpected_imports", namesWithin(unexpected, 200));
      const missing = missingExports(kind, module);
      if (missing.length > 0) return fail("bad_exports", "module does not export " + missing.join(","));
      modules.set(kind, module);
      return ok(new Uint8Array(0));
    } catch (e) {
      return failFrom(e);
    }
  }

  async function call(kind, requestInput, entropyInput, maxOutputBytes, maxMemoryPages) {
    try {
      const module = kindOk(kind) ? modules.get(kind) : undefined;
      if (module === undefined) return fail("trap", "module not loaded");
      if (!count(maxOutputBytes) || !count(maxMemoryPages)) return fail("trap", "limits are not non-negative integers");
      const request = await bytesOf(requestInput, "the request");
      if (kind === "snp") {
        if (entropyInput !== null) return fail("trap", "snp takes no entropy");
        return callAllocRun(module, request, maxOutputBytes, maxMemoryPages);
      }
      const entropy = await bytesOf(entropyInput, "the entropy");
      return runCommand(module, request, entropy, maxOutputBytes, maxMemoryPages);
    } catch (e) {
      return failFrom(e);
    }
  }

  function overLimit(memory, maxPages) { return memory.buffer.byteLength > maxPages * PAGE; }

  // A pointer and a length from the guest, both unsigned, inside its memory. memory.buffer is read again on every use: it is
  // detached when the guest grows.
  function fits(memory, offset, count) { return offset + count <= memory.buffer.byteLength; }

  /** snp: alloc(len) -> ptr, then run(ptr, len) -> i64 (out_ptr << 32 | out_len), on a new instance. No imports. */
  function callAllocRun(module, request, maxOut, maxPages) {
    const exports = new WebAssembly.Instance(module, {}).exports;
    const memory = exports.memory;
    if (exports.alloc.length !== 1 || exports.run.length !== 2) return fail("bad_exports", "module does not export alloc and run");
    if (overLimit(memory, maxPages)) return fail("memory_limit", "initial memory above the limit");
    let packed;
    try {
      const pointer = exports.alloc(request.length) >>> 0;
      if (!fits(memory, pointer, request.length)) return fail("trap", "alloc returned a buffer outside memory");
      new Uint8Array(memory.buffer, pointer, request.length).set(request);
      const result = exports.run(pointer, request.length);
      if (typeof result !== "bigint") return fail("bad_exports", "run did not return an i64");
      packed = BigInt.asUintN(64, result);
    } catch (e) {
      if (overLimit(memory, maxPages)) return fail("memory_limit", "memory grew above the limit");
      return failFrom(e);
    }
    // Checked after the guest returns, even with a reply in hand: dcap.wasm declares no maximum, snp-tdx-verifier.wasm 2048 pages.
    if (overLimit(memory, maxPages)) return fail("memory_limit", "memory grew above the limit");
    const count = Number(packed & 0xffffffffn);
    const pointer = Number(packed >> 32n);
    if (count > maxOut) return fail("output_too_large", "reply of " + count + " bytes");
    if (!fits(memory, pointer, count)) return fail("trap", "reply outside memory");
    return ok(new Uint8Array(memory.buffer, pointer, count));
  }

  /** dcap: a WASI command on a new instance; the request on standard input, the reply what it writes to standard output. */
  function runCommand(module, request, entropy, maxOut, maxPages) {
    const state = { request: request, cursor: 0, entropy: entropy, drawn: 0, out: [], outBytes: 0, maxOut: maxOut, memory: null,
      exit: null, abort: null };
    const exports = new WebAssembly.Instance(module, { [WASI]: wasi(state) }).exports;
    state.memory = exports.memory;
    if (overLimit(state.memory, maxPages)) return fail("memory_limit", "initial memory above the limit");
    try {
      exports._start();
    } catch (e) {
      if (!(e instanceof Exit)) {
        if (overLimit(state.memory, maxPages)) return fail("memory_limit", "memory grew above the limit");
        return failFrom(e);
      }
    }
    // A host abort or an exit is kept in the call's state as well as thrown, so a guest that caught the unwind still ends here.
    if (state.abort !== null) return failFrom(state.abort);
    if (overLimit(state.memory, maxPages)) return fail("memory_limit", "memory grew above the limit");
    // _start returning without proc_exit is a normal end (the usual path). proc_exit(0) is one too. Nonzero is a failure, and no
    // reply is returned, whatever standard output holds.
    if (state.exit !== null && state.exit !== 0) return fail("exit", "exited with status " + state.exit);
    const reply = new Uint8Array(state.outBytes);
    let at = 0;
    for (const chunk of state.out) { reply.set(chunk, at); at += chunk.length; }
    return ok(reply);
  }

  /**
   * The six WASI functions, closed over one call's state. No files, no arguments, no environment: descriptors other than 0, 1 and
   * 2 are EBADF, and the environment is empty. Every count, length and pointer comes from the guest as an unsigned 32-bit value,
   * so each is read as one (>>> 0) and checked against the guest's memory before use; a bad one gets an errno, as upstream's
   * WASI host gives it, not an exception.
   */
  function wasi(state) {
    function memory() {
      if (state.memory === null || state.memory === undefined) throw new Abort("trap", "WASI call without an exported memory");
      return state.memory;
    }
    function abort(code, detail) { state.abort = new Abort(code, detail); throw state.abort; }
    /** The (pointer, length) pairs of an iovec array, or null if the array or any buffer it names lies outside memory. */
    function iovecs(pointer, count) {
      const m = memory();
      if (!fits(m, pointer, count * 8)) return null;
      const view = new DataView(m.buffer);
      const vectors = [];
      for (let i = 0; i < count; i++) {
        const p = view.getUint32(pointer + 8 * i, true), l = view.getUint32(pointer + 8 * i + 4, true);
        if (!fits(m, p, l)) return null;
        vectors.push([p, l]);
      }
      return vectors;
    }
    return Object.freeze({
      fd_read(fd, iovs, n, nread) {
        fd >>>= 0; iovs >>>= 0; n >>>= 0; nread >>>= 0;
        if (fd !== 0) return BAD_DESCRIPTOR;
        if (n > MAX_IOVECS) return INVALID;
        const vectors = iovecs(iovs, n);
        if (vectors === null || !fits(memory(), nread, 4)) return FAULT;
        let total = 0;
        for (const [p, l] of vectors) {
          // Copies from the request bytes only, advancing a cursor; at the end it reads 0 bytes.
          const count = Math.min(l, state.request.length - state.cursor);
          new Uint8Array(memory().buffer, p, count).set(state.request.subarray(state.cursor, state.cursor + count));
          state.cursor += count;
          total += count;
        }
        new DataView(memory().buffer).setUint32(nread, total, true);
        return SUCCESS;
      },
      fd_write(fd, iovs, n, nwritten) {
        fd >>>= 0; iovs >>>= 0; n >>>= 0; nwritten >>>= 0;
        if (fd !== 1 && fd !== 2) return BAD_DESCRIPTOR;
        if (n > MAX_IOVECS) return INVALID;
        const vectors = iovecs(iovs, n);
        if (vectors === null || !fits(memory(), nwritten, 4)) return FAULT;
        let total = 0;
        for (const [p, l] of vectors) {
          total += l;
          // Standard error is counted and dropped, never stored. A zero-length vector adds nothing.
          if (fd !== 1 || l === 0) continue;
          if (state.outBytes + l > state.maxOut) abort("output_too_large", "standard output over " + state.maxOut + " bytes");
          state.out.push(new Uint8Array(memory().buffer, p, l).slice());
          state.outBytes += l;
        }
        // At most 1024 vectors inside a 32-bit memory; clamped to the 32-bit field.
        new DataView(memory().buffer).setUint32(nwritten, Math.min(total, 0xffffffff), true);
        return SUCCESS;
      },
      environ_sizes_get(count, size) {
        count >>>= 0; size >>>= 0;
        if (!fits(memory(), count, 4) || !fits(memory(), size, 4)) return FAULT;
        const view = new DataView(memory().buffer);
        view.setUint32(count, 0, true);
        view.setUint32(size, 0, true);
        return SUCCESS;
      },
      environ_get(environ, buf) {
        return SUCCESS;
      },
      random_get(buf, len) {
        buf >>>= 0; len >>>= 0;
        if (!fits(memory(), buf, len)) return FAULT;
        // This call's entropy: bytes from the host's CSPRNG (SecureRandom on Android), handed over with the request. dcap.wasm's verdict does not depend
        // on them (one 16-byte draw per run, the shape of Rust's HashMap seed); a predictable seed would still be a hash-flooding
        // lever on attacker-shaped collateral. Never a JavaScript generator, never zeros: fewer bytes left than asked stops the call.
        if (state.entropy.length - state.drawn < len) abort("entropy_exhausted", "random_get of " + len + " bytes");
        new Uint8Array(memory().buffer, buf, len).set(state.entropy.subarray(state.drawn, state.drawn + len));
        state.drawn += len;
        return SUCCESS;
      },
      proc_exit(code) {
        // The first exit stands: a guest that catches the unwind and exits again (0, say) still failed with its first status.
        if (state.exit === null) state.exit = code | 0;
        throw new Exit(state.exit);
      },
    });
  }

  Object.defineProperty(globalThis, "__verifier", {
    value: Object.freeze({ probe: probe, load: load, call: call, toBase64: toBase64, fromBase64: fromBase64, faults: FAULTS }),
    writable: false, configurable: false, enumerable: false,
  });
})();
"verifier-glue-ready";

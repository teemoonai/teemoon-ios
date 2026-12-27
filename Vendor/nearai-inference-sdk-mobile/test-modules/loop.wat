;; Shaped like snp-tdx-verifier.wasm (alloc and run), but run never returns.
;; The loader's deadline must stop it.
(module
  (memory (export "memory") 1)
  (func (export "alloc") (param i32) (result i32) (i32.const 1024))
  (func (export "run") (param i32 i32) (result i64)
    (loop $forever (br $forever))
    (i64.const 0)))

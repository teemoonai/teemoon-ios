;; Shaped like snp-tdx-verifier.wasm. run reads a little-endian i32 page count
;; from its input and grows memory by that much. If the growth is refused it
;; traps; otherwise it returns {"result":{}}.
(module
  (memory (export "memory") 1)
  (data (i32.const 0) "{\"result\":{}}")
  (func (export "alloc") (param i32) (result i32) (i32.const 1024))
  (func (export "run") (param $ptr i32) (param $len i32) (result i64)
    (if (i32.eq (memory.grow (i32.load (local.get $ptr))) (i32.const -1))
      (then unreachable))
    (i64.const 13)))

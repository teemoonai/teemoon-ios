;; A WASI command that writes to standard error before, between and after the two halves of its
;; reply on standard output. Standard error is counted and dropped: the reply is standard output
;; alone, {"result":{}}, and each write to descriptor 2 reports all of its bytes as written. The
;; number of bytes the three standard-error writes reported follows the reply, as one byte, so a
;; host that reports none is seen.
(module
  (import "wasi_snapshot_preview1" "fd_write" (func $fd_write (param i32 i32 i32 i32) (result i32)))
  (memory (export "memory") 1)
  (data (i32.const 0) "{\"result\":{}}")
  (data (i32.const 32) "panicked at")
  (func $err (result i32)
    ;; iovec at 100: (32, 11)
    (i32.store (i32.const 100) (i32.const 32))
    (i32.store (i32.const 104) (i32.const 11))
    (i32.store (i32.const 200) (i32.const 0))
    (drop (call $fd_write (i32.const 2) (i32.const 100) (i32.const 1) (i32.const 200)))
    (i32.load (i32.const 200)))
  (func $out (param $ptr i32) (param $len i32)
    (i32.store (i32.const 100) (local.get $ptr))
    (i32.store (i32.const 104) (local.get $len))
    (drop (call $fd_write (i32.const 1) (i32.const 100) (i32.const 1) (i32.const 200))))
  (func (export "_start") (local $reported i32)
    (local.set $reported (call $err))
    (call $out (i32.const 0) (i32.const 6))
    (local.set $reported (i32.add (local.get $reported) (call $err)))
    (call $out (i32.const 6) (i32.const 7))
    (local.set $reported (i32.add (local.get $reported) (call $err)))
    (i32.store8 (i32.const 64) (local.get $reported))
    (call $out (i32.const 64) (i32.const 1))))

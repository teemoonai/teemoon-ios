;; A WASI command that asks random_get for the number of bytes given as a little-endian i32 on
;; standard input, then writes those bytes to standard output. The host's entropy for one call is
;; finite: asking for more than it holds must stop the call, never return zeros or repeat bytes.
(module
  (import "wasi_snapshot_preview1" "fd_read" (func $fd_read (param i32 i32 i32 i32) (result i32)))
  (import "wasi_snapshot_preview1" "random_get" (func $random_get (param i32 i32) (result i32)))
  (import "wasi_snapshot_preview1" "fd_write" (func $fd_write (param i32 i32 i32 i32) (result i32)))
  (memory (export "memory") 1)
  (func (export "_start") (local $n i32)
    ;; read four bytes of input into 0
    (i32.store (i32.const 100) (i32.const 0))
    (i32.store (i32.const 104) (i32.const 4))
    (drop (call $fd_read (i32.const 0) (i32.const 100) (i32.const 1) (i32.const 200)))
    (local.set $n (i32.load (i32.const 0)))
    (drop (call $random_get (i32.const 1024) (local.get $n)))
    (i32.store (i32.const 100) (i32.const 1024))
    (i32.store (i32.const 104) (local.get $n))
    (drop (call $fd_write (i32.const 1) (i32.const 100) (i32.const 1) (i32.const 200)))))

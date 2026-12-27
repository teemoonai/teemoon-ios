;; A WASI command that writes "hello" to standard output through three iovecs, the first and last
;; of length zero (the last at the very end of memory), then writes the nwritten that call
;; reported (5) as 4 little-endian bytes. Zero-length vectors add nothing and are not an error.
(module
  (import "wasi_snapshot_preview1" "fd_write" (func $fd_write (param i32 i32 i32 i32) (result i32)))
  (memory (export "memory") 1)
  (data (i32.const 16) "hello")
  (func (export "_start")
    ;; iovecs at 100: (16, 0), (16, 5), (65536, 0)
    (i32.store (i32.const 100) (i32.const 16))
    (i32.store (i32.const 104) (i32.const 0))
    (i32.store (i32.const 108) (i32.const 16))
    (i32.store (i32.const 112) (i32.const 5))
    (i32.store (i32.const 116) (i32.const 65536))
    (i32.store (i32.const 120) (i32.const 0))
    (drop (call $fd_write (i32.const 1) (i32.const 100) (i32.const 3) (i32.const 200)))
    ;; iovec at 300: (200, 4): the nwritten just stored
    (i32.store (i32.const 300) (i32.const 200))
    (i32.store (i32.const 304) (i32.const 4))
    (drop (call $fd_write (i32.const 1) (i32.const 300) (i32.const 1) (i32.const 400)))))

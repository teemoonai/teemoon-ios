;; Shaped like dcap.wasm, which declares no memory maximum. It reads a little-endian i32 page
;; count from standard input and grows memory by that much. If the growth is refused it traps;
;; otherwise it writes {"result":{}} to standard output and returns.
(module
  (import "wasi_snapshot_preview1" "fd_read" (func $fd_read (param i32 i32 i32 i32) (result i32)))
  (import "wasi_snapshot_preview1" "fd_write" (func $fd_write (param i32 i32 i32 i32) (result i32)))
  (memory (export "memory") 1)
  (data (i32.const 0) "{\"result\":{}}")
  (func (export "_start")
    ;; iovec at 100: (64, 4): the page count
    (i32.store (i32.const 100) (i32.const 64))
    (i32.store (i32.const 104) (i32.const 4))
    (drop (call $fd_read (i32.const 0) (i32.const 100) (i32.const 1) (i32.const 200)))
    (if (i32.eq (memory.grow (i32.load (i32.const 64))) (i32.const -1))
      (then unreachable))
    ;; iovec at 100: (0, 13)
    (i32.store (i32.const 100) (i32.const 0))
    (i32.store (i32.const 104) (i32.const 13))
    (drop (call $fd_write (i32.const 1) (i32.const 100) (i32.const 1) (i32.const 200)))))

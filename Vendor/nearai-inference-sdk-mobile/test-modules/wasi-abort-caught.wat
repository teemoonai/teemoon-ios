;; A WASI command that writes thirteen bytes to standard output inside a catch_all (legacy
;; exception handling), then two more bytes, and returns. Under an output limit below thirteen the
;; host stops the call from inside fd_write; a guest that catches that unwind and carries on must
;; still end as the host's failure, with no reply, whatever it writes afterwards.
(module
  (import "wasi_snapshot_preview1" "fd_write" (func $fd_write (param i32 i32 i32 i32) (result i32)))
  (memory (export "memory") 1)
  (data (i32.const 0) "{\"result\":{}}")
  (func (export "_start")
    ;; iovec at 100: (0, 13)
    (i32.store (i32.const 100) (i32.const 0))
    (i32.store (i32.const 104) (i32.const 13))
    (try
      (do (drop (call $fd_write (i32.const 1) (i32.const 100) (i32.const 1) (i32.const 200))))
      (catch_all))
    ;; iovec at 100: (11, 2): "}}"
    (i32.store (i32.const 100) (i32.const 11))
    (i32.store (i32.const 104) (i32.const 2))
    (drop (call $fd_write (i32.const 1) (i32.const 100) (i32.const 1) (i32.const 200)))))

;; A WASI command that calls proc_exit(3), catches the unwind (a catch_all around the call, legacy
;; exception handling), writes a complete-looking reply and calls proc_exit(0). The first exit
;; code is the one that counts: the host must report status 3 and return no reply.
(module
  (import "wasi_snapshot_preview1" "fd_write" (func $fd_write (param i32 i32 i32 i32) (result i32)))
  (import "wasi_snapshot_preview1" "proc_exit" (func $proc_exit (param i32)))
  (memory (export "memory") 1)
  (data (i32.const 0) "{\"result\":{}}")
  (func (export "_start")
    (try
      (do (call $proc_exit (i32.const 3)))
      (catch_all))
    ;; iovec at 100: (0, 13)
    (i32.store (i32.const 100) (i32.const 0))
    (i32.store (i32.const 104) (i32.const 13))
    (drop (call $fd_write (i32.const 1) (i32.const 100) (i32.const 1) (i32.const 200)))
    (call $proc_exit (i32.const 0))))

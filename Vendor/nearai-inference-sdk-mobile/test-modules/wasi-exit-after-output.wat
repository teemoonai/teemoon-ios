;; A WASI command that writes a complete-looking reply to standard output, then calls
;; proc_exit(3). A nonzero exit is a failure: the host must return no reply, whatever fd 1 holds.
(module
  (import "wasi_snapshot_preview1" "fd_write" (func $fd_write (param i32 i32 i32 i32) (result i32)))
  (import "wasi_snapshot_preview1" "proc_exit" (func $proc_exit (param i32)))
  (memory (export "memory") 1)
  (data (i32.const 0) "{\"result\":{}}")
  (func (export "_start")
    ;; iovec at 100: (0, 13)
    (i32.store (i32.const 100) (i32.const 0))
    (i32.store (i32.const 104) (i32.const 13))
    (drop (call $fd_write (i32.const 1) (i32.const 100) (i32.const 1) (i32.const 200)))
    (call $proc_exit (i32.const 3))))

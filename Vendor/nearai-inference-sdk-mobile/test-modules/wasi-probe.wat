;; A WASI command that reports what the host gives it. It writes sixteen bytes
;; to standard output, four little-endian i32 values:
;;   the environment variable count, the environment's total size,
;;   the errno of fd_read on descriptor 3, the errno of fd_write on descriptor 3.
;; Then it echoes standard input after them.
(module
  (import "wasi_snapshot_preview1" "environ_sizes_get" (func $env_sizes (param i32 i32) (result i32)))
  (import "wasi_snapshot_preview1" "fd_read" (func $fd_read (param i32 i32 i32 i32) (result i32)))
  (import "wasi_snapshot_preview1" "fd_write" (func $fd_write (param i32 i32 i32 i32) (result i32)))
  (memory (export "memory") 1)
  (func (export "_start") (local $n i32)
    ;; Poison the result slots so that a host that writes nothing is caught.
    (i32.store (i32.const 0) (i32.const -1))
    (i32.store (i32.const 4) (i32.const -1))
    (drop (call $env_sizes (i32.const 0) (i32.const 4)))
    ;; iovec at 100: buffer 1024, length 4096
    (i32.store (i32.const 100) (i32.const 1024))
    (i32.store (i32.const 104) (i32.const 4096))
    (i32.store (i32.const 8) (call $fd_read (i32.const 3) (i32.const 100) (i32.const 1) (i32.const 200)))
    (i32.store (i32.const 12) (call $fd_write (i32.const 3) (i32.const 100) (i32.const 1) (i32.const 200)))
    ;; read standard input into 1024
    (drop (call $fd_read (i32.const 0) (i32.const 100) (i32.const 1) (i32.const 200)))
    (local.set $n (i32.load (i32.const 200)))
    ;; write the sixteen result bytes, then the input
    (i32.store (i32.const 100) (i32.const 0))
    (i32.store (i32.const 104) (i32.const 16))
    (i32.store (i32.const 108) (i32.const 1024))
    (i32.store (i32.const 112) (local.get $n))
    (drop (call $fd_write (i32.const 1) (i32.const 100) (i32.const 2) (i32.const 200)))))

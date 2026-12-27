;; The alloc/run shape with run returning an i32 instead of the packed i64: the host must refuse
;; it (bad_exports), never read the i32 as a pointer and length.
(module
  (memory (export "memory") 1)
  (func (export "alloc") (param i32) (result i32) (i32.const 1024))
  (func (export "run") (param i32 i32) (result i32) (i32.const 13)))

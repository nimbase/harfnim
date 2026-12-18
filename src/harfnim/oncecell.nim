## Write-once values that several threads can fill and read.
##
## Fonts parse some tables only when they are first needed. A `OnceCell`
## holds such a result inside shared, immutable font data. The first
## thread to finish publishes its value through a thetos `Atom` with a
## compare-and-swap. A thread that loses the race drops its own result
## and uses the published one. The cell never changes after that, so
## readers borrow the value after one acquire load, without touching
## reference counts.
##
## `T` must be safe to share between threads. The `Atom` behind each cell
## enforces that at compile time under `--mm:arc` and `--mm:orc`.

import std/atomics

import pkg/thetos/[atom, box]

export box

type OnceCell*[T] = object
  ## A value computed at most once per winner and then shared. It cannot be
  ## copied: keep it in memory that stays put, such as a `Box` payload or
  ## the items of a sequence that never grows.
  owner: Atom[Box[T]] ## Keeps the published value alive.
  value: Atomic[ptr T] ## The published value, or nil.

proc peek*[T](c: var OnceCell[T]): ptr T {.inline.} =
  ## The published value, or nil before any thread has published one.
  c.value.load(moAcquire)

proc publish*[T](c: var OnceCell[T], value: sink T): ptr T =
  ## Publishes `value` unless another thread already published one, and
  ## returns the published value. The cell owns it until the cell is
  ## destroyed.
  result = c.peek()
  if result != nil:
    return
  let candidate = box(value)
  let winner = c.owner.update(
    proc(old: Box[T]): Box[T] =
      (if old.isEmpty: candidate else: old)
  )
  result = unsafeAddr winner.unsafeGet()
  c.value.store(result, moRelease)

template getOrPublish*[T](c: var OnceCell[T], compute: untyped): ptr T =
  ## The published value; evaluates `compute` and publishes it when the
  ## cell is still empty.
  var p = c.peek()
  if p == nil:
    p = c.publish(compute)
  p

template sharedVar*[T](b: Box[T]): var T =
  ## Writable view of a box payload, for its `OnceCell`, `Atom` and
  ## `Atomic` fields only. Every other field stays immutable once the box
  ## is shared.
  cast[ptr T](unsafeAddr b.unsafeGet())[]

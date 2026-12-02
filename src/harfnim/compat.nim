## Standard-library adapters used by both compiler paths.

when defined(nimony):
  import std/[bitops, options]

  template none*[T: HasDefault](t: typedesc[T]): Option[T] =
    options.none[T]()

  type CatchableError* = Exception

  template raiseValueError*(msg: string) =
    raise ValueError

  template countTrailingZeroBits*(v: uint32): int =
    trailingZeroBits(v)

  template countLeadingZeroBits*(v: uint32): int =
    leadingZeroBits(v)

else:
  template raiseValueError*(msg: string) =
    raise newException(ValueError, msg)

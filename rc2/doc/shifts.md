# Shifts by any count

`prim__shl_*` and `prim__shr_*` take any number as the count. The type checker computes a shift of literals
itself, on Chez, and accepts the answer as a proof (`prim__shr_Integer 12345 18446744073709551616 = 0` by `Refl`), so
the running program has to come to the same answer.

## The rule

A shift acts on the unbounded integer, as Chez's `ash` does, and the answer is then truncated to the type.

| Count | `shl` | `shr` |
|---|---|---|
| past every bit of the value | 0 (an `Integer`: see below) | 0, or -1 for a negative value |
| negative, `-n` | `shr` by `n` | `shl` by `n` |

In the standard library the count of `Data.Bits` is a `Nat` for an `Integer` and less than the width for a
fixed-width type, so only the primitives get a negative count, but `shiftR` gets to the first row.

- **Fixed width** (`numeric.h`, `IDRIS2RC2_SHIFTS_SIGNED`): the count comes as a `uint64_t`, so a negative one is past
  the width, and a shift inside the width costs the one comparison it did before.
- **`Integer`** (`idris2rc2_integerShift`, and `idris2rc2_integerShiftSlow` past the immediates): GMP takes an unsigned
  count of 64 bits. A larger one counts as the largest, which shifts everything out to the right.

Before, an `Integer`'s count was `mpz_get_ui` of it, the low 64 bits of its magnitude: `12345` shifted right by 2^64 was
`12345`, and a negative count shifted the way a positive one does. A negative count of a fixed width was one past the
width. RefC does the first two as well.

## Where there is no answer to agree with

- **An `Integer` shifted left by more bits than the memory holds**, unless it is 0: the program stops, as on Chez (GMP
  raises `SIGFPE` from 2^37 bits on, Chez says `out of memory`). A left shift by 2^64 used to give the value itself.
- **`shr` of a fixed width by a negative count, when the answer is outside the type**: neither the type checker nor Chez
  truncates it, so they hold an `Int8` of 1280 for `prim__shr_Int8 5 (-8)`. rc2 truncates it, to 0, as it does for `shl`.

## Folding

`ConstFold.constFoldOp` computes a shift of constants on the compiler's own host, which is what the type checker does
too. It leaves three to the runtime (`unsafeShift`): a count of more than 256 either way, where the host would make a
number that fills the memory or, from about 2^90 on, not come back from a shift to the right, and a fixed width's `shr`
by a negative count, for the untruncated answer above.

## Tests

`tests/Test168NumericEdge/ShiftCount`: the saved output is Chez's, but for the last section, which Chez can't print. Some
of the answers stand in the test as proofs, and one of them rules out a branch that the program used to take.

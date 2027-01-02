# Cast constant folding: excluded directions and why (investigated, not pursued further)

`Compiler.RC2.Opts.ConstFold`'s `foldableOp` (see its own doc comment) folds
`Cast` only for fixed-width int/`Integer` operands on both sides, plus
fixed-width int/`Integer` -> `String`. This document records why three
further directions -- `Char -> String`, `Double -> String`, and any
`String`-sourced `Cast` -- were investigated and found unsafe to fold,
so a future session doesn't have to re-derive any of this before
touching `foldableOp` again. A fourth section covers the reverse case:
`Double` arithmetic and `int -> Double`, which *are* safe to fold but
are currently held back by the same blanket `safeConst` `Db` exclusion.

## `Char -> String`: `stripQuotes` mishandles multi-character escapes

Upstream `Core.Primitives.getOp`'s `Cast` dispatch ignores the source
type and dispatches purely on the target (`getOp (Cast _ y) = castTo
y`, `idris2-src/src/Core/Primitives.idr:610`). `castTo StringType =
castString` (`Primitives.idr:551,563`), and `castString`'s `Ch` case
(`Primitives.idr:42`) is:

```idris2
castString [NPrimVal fc (Ch i)] = Just (NPrimVal fc (Str (stripQuotes (show i))))
```

`stripQuotes` (`idris2-src/src/Libraries/Utils/String.idr:10-11`)
strips exactly one character off each end. That's correct for a plain
printable character (`show 'A' = "'A'"`, stripped to `"A"`), but
`Show Char`'s own escaping (`libs/prelude/Prelude/Show.idr`,
`showLitChar`) renders every codepoint above `'\DEL'` (0x7F), plus
named control characters like `'\n'`, as a **multi-character** escape
sequence: `show '\n' = "'\n'"` (backslash-n, two characters inside the
quotes), `show` of codepoint 0x3042 (`'あ'`) similarly escapes to a
multi-character numeric form. `stripQuotes` only ever removes one
character per end, so for any such codepoint the result is the escape
sequence's own text (e.g. backslash followed by `n`), not the actual
character. `Compiler.RC2.Opts.ConstFold.constFoldOp` calls upstream's
`getOp` unmodified (no reimplementation), so folding `Cast CharType
StringType` would inherit this bug verbatim -- confirmed by hand: `cast
'あ'` folded through `castString` would yield the wrong multi-byte
escape text instead of the correct UTF-8 encoding rc2's own runtime
(`support/rc2/numeric.c`'s `idris2rc2_cast_Char_to_string`, a plain
codepoint-to-UTF8-bytes encoder with no escaping at all) produces.

`foldableOp`'s `Cast from StringType` case is gated on `isJust (intKind
from)`, and `intKind CharType = Nothing`, so this exclusion is already
automatic -- there's no separate `Cast CharType StringType = False`
clause to maintain. The risk this document flags is specifically that
a future "simplification" collapsing `Cast from StringType` into the
generic `isJust (intKind from) && isJust (intKind to)` rule would
*still* exclude `Char` correctly (same reason), so the real risk is
someone fixing the underlying `stripQuotes` bug upstream (or replacing
`castString`'s `Ch` case with a correct implementation) without
rc2 ever re-examining whether it's then safe to widen `foldableOp`.

Test: `rc2/tests/Test17ConstFold.idr`'s `castCharToStringNotFolded`
casts `'あ'` (deliberately a non-ASCII codepoint, not a plain letter --
folding it, if the exclusion ever regressed, would produce a visibly
wrong string instead of coincidentally matching) and checks the
runtime output is the correct UTF-8 encoding.

## `Double -> String`: the same answer, still not folded

`castString`'s `Db` case (`Primitives.idr:41`) is `Str (show i)`: what the
host writes, Chez's `number->string`. The type checker uses it too, so a
proof can rest on the text (`the String (cast 1.0e10) = "1e10"` by
`Refl`), and `idris2rc2_cast_Double_to_string` keeps to the rule of the
casts from `String` (below): it gives what the type checker computes.

- **Digits**: the fewest that read back as the same `Double`, of those the
  nearest to it, and the larger of two as near. `2.0` to the `-25`th,
  2.98023223876953125e-8, is `2.9802322387695313e-8`. This is the free-format
  algorithm of Burger and Dybvig, which Chez uses. Rounding the value to 1, 2,
  ... 17 digits until one reads back is not the same: below a power of two the
  next `Double` is half as far away as above it, so the nearest 16-digit
  number may not read back while another one does.
- **Notation**: plain from 0.001 up to 10^10, `<m>e<n>` otherwise: `0.001`,
  `1e-4`, `9999999999.0`, `1e10`, `1.2345e-4`.
- **The rest**: `0.0`, `-0.0`, `+inf.0`, `-inf.0`, `+nan.0`, and a subnormal
  with the number of bits of its mantissa, `5e-324|1`.

Checked on 308,199 values against Chez, byte for byte: every power of two
and of ten with its neighbours, random bits, subnormals, short binary
fractions, large integers and short decimals.

- RefC writes `"%f"` and node JavaScript's notation, so there the type
  checker and the program can still disagree.
- C reads back only the plain forms in full, and the text costs more time
  than `snprintf`. Both were given up on purpose (`KNOWN-BUGS.md`, "the
  text of a number follows the type checker, not C").
- `Data.Double.Convert.fastShow` of `libs/rc2base` gives the same.

The cast could be folded now, but `ConstFold.safeConst` excludes `Db`
from every PrimFn (the next section), and `foldableOp`'s own `Cast from
StringType = isJust (intKind from)` adds a second, independent block
(`intKind DoubleType = Nothing`).

Test: `castDoubleToStringNotFolded` in `Test17ConstFold.idr`, and
`Test168NumericEdge/DoubleString`, with the type checker's own answers as
proofs.

## `Double` arithmetic and `Int`/`Integer` -> `Double`: fold-safe, held back only by `safeConst`'s blanket `Db` (comparisons now fold)

`safeConst (Db _) = False` is a single blunt switch that stops
`constFoldOp` folding **any** PrimFn whose operands include a `Db`
literal -- not just the two `Cast` directions above but also
`Add`/`Sub`/`Mul`/`Div`/`Neg DoubleType`, the `Double` comparisons (no
longer: see the end of this section),
`DoubleSqrt`/`DoubleFloor`/`DoubleCeiling`, the transcendentals
(`DoubleExp`/`Log`/`Pow`/`Sin`/`Cos`/`Tan`/`ASin`/`ACos`/`ATan`), and
`Cast (fixed-width int / Integer) -> DoubleType`. `getOp` implements
every one of these (`Primitives.idr:212-495`, `castDouble` at
`:129-141`), so the only thing standing between them and a compile-time
fold is that one guard (plus, for the `Cast _ -> Double` shape,
`foldableOp`'s `intKind DoubleType = Nothing`).

Of that set, the arithmetic and comparisons are actually **safe** to
fold: IEEE 754 binary64 add/sub/mul/div/neg and ordered comparison are
bit-exact and identical between the host evaluator (`getOp`'s
`add (Db x) (Db y) = Db (x + y)` etc., whatever backend built the
compiler) and rc2's C runtime (hardware `double`). `DoubleSqrt` is
IEEE-mandated correctly-rounded, and `DoubleFloor`/`DoubleCeiling` are
exact, so those three are safe too. `Cast (fixed-width int / Integer)
-> Double` is round-to-nearest-even by IEEE, agreed on by host and
target (a very large `Integer` only loses precision past 2^53, and
both round it the same way).

What must stay excluded even if the blanket rule is relaxed:

- `Cast DoubleType StringType` and `Cast StringType DoubleType` -- a
  compiler built by another backend would fold with that backend's rule
  (the two neighbouring sections).
- `Cast DoubleType -> (fixed-width int)` -- truncation-toward-zero of
  an out-of-range or NaN operand is platform-defined; blocked for every
  integer target by `intKind DoubleType = Nothing`.
- The transcendentals -- `doubleOp exp` and friends call the *host's*
  libm (via whatever backend built the compiler, e.g. Chez's `flexp`),
  which is not guaranteed to agree with the target's C `libm` to the
  last ULP.

So enabling this is not a one-line change: `safeConst` (or a companion
check in `constFoldOp`) has to become aware of *which* PrimFn it's
guarding, `foldableOp` needs a `Cast from DoubleType = isJust (intKind
from)` clause (written like the `Cast from StringType` case so
`Char -> Double` isn't dragged in), and `Inline.idr`'s `allLiteralArgs`
overflow guard -- which reuses `safeConst` -- has to keep working (its
concern is fixed-width *integer* wraparound under gcc
`-Werror=overflow`, which a `Double` chain can't trigger, so dropping
`Db` from its `hasUnfoldableConst` is fine). Investigated 2026-09-10,
not yet done -- see `git log` for the fusion commit this was split off
from.

The comparisons fold since 2026-11-26: `constFoldOp` lets one through
`safeConst` (its `compares`), since a constant-case alt now makes its
scrutinee a constant (`const-caf-fold.md`, "Constant-case alts") and
`2.5 > 1.0` was then left in the IR. `safeConst` itself, and so
`InlineCExp`'s guard, is unchanged.

## `String` as `Cast`'s source: the same answer, still not folded

`Core.Primitives.getOp`'s `Cast` dispatch also admits `String` as a
*source* for several targets -- `castInteger`/`castInt`/`castDouble`
(`Primitives.idr:58,73,140`) all have a `Str` case that parses the
string via the host's own `Prelude.Cast String X` instance
(`prim__cast_StringInteger` etc., a backend-defined primitive). The type
checker uses the same `getOp`, so a proof can rest on its answer:

```idris
prf : the Integer (cast "1 2") = 0
prf = Refl
```

rc2's runtime used `mpz_set_str`, `atoi`/`atoll` and a parser of its own
for these casts, and the program with this proof printed 12. So the
runtime casts now keep to one rule before all others: **they give what
the type checker computes**. That is the cast of the host, Chez's
`string->number`, and `rc2/support/rc2/idris2rc2_numeric.c` reads its
syntax:

| String | `Integer`, `Int` ... | `Double` |
| --- | --- | --- |
| `"12"`, `"+12"`, `"0012"` | 12 | 12.0 |
| `"3.7"`, `"3."`, `"1e3"` | 3, 3, 1000 | 3.7, 3.0, 1000.0 |
| `"1/2"`, `"7/2"`, `"1/2e3"` | 0, 3, 500 | 0.5, 3.5, 500.0 |
| `"1d3"` (also `s`, `f`, `l`), `"1##"`, `"1.5\|24"` | 1000, 100, 1 | 1000.0, 100.0, 1.5 |
| `"1+0i"`, `"1@0"` | 1 | 1.0 |
| `"+inf.0"`, `"-inf.0"`, `"+nan.0"`, `"1e400"` | 0, the type checker stops | inf, -inf, nan, inf |
| `"1+2i"`, `"1@1"` (not real) | 0, the type checker stops | 0.0, not a `Double` in the type checker |
| anything else: `""`, `" 5"`, `"5 "`, `"1 2"`, `"12abc"`, `"1_000"`, `"0x10"`, `"nan"` | 0 | 0.0 |

An integer type drops the fraction and wraps; the type checker does not
compute a cast from `String` to a type other than `Integer`, `Int` and
`Double`. An `Int` past its range wraps too (`atoll` stopped at its ends).

- RefC and node have their own rules, so there the type checker and the
  program can still disagree.
- A compiler that rc2 itself built computes casts with this runtime, so
  the two agree whatever the rule is. With the old casts it accepted
  `the Integer (cast "1 2") = 12`, which the Chez-built compiler rejects.
- Known to differ still: a ratio with an exponent or a `#` whose
  numerator or denominator is over about 1.8e308 (309 digits). Chez's
  rounding of those is not copied in full.
- `Data.Double.Convert.fastParse` of `libs/rc2base` gives the same, except
  that it is handed a C string, which ends at a NUL.

Also note `getOp`'s own `castBits8`/`castInt8`/etc. (the fixed-width
integer targets, via `constantIntegerValue`,
`Primitives.idr:76-87`) have **no** `Str` case at all -- `String ->
Bits8` and friends already return `Nothing` from `getOp` itself,
independent of anything `foldableOp` does. Only `String -> Integer/Int
(unsuffixed)/Double` are live enough at the `getOp` layer to need an
explicit exclusion; `String -> Int` and `String -> Double` are both
kept out by `intKind StringType = Nothing` in the general rule.
`String -> Integer` is the one combination that's both live at the
`getOp` layer and not otherwise excluded, so `foldableOp`'s general
`Cast from to = isJust (intKind from) && isJust (intKind to)` rule
handles it correctly today (`intKind StringType = Nothing`) -- but,
same caution as the `Char` case above, this is a side effect of
`intKind`'s current definition, not a hand-maintained safety check, so
don't assume it stays excluded if `intKind` or the general rule ever
changes shape.

Test: `castStringToIntegerNotFolded` in `Test17ConstFold.idr`.

## Files

- `rc2/src/Compiler/RC2/Opts/ConstFold.idr` -- `foldableOp`'s own doc
  comment carries the short version of this reasoning; this document
  is the full write-up.
- `idris2-src/src/Core/Primitives.idr` -- `castString`/`castTo`/
  `castInt`/`castInteger`/`castDouble`, lines ~31-160, 550-613.
- `idris2-src/libs/prelude/Prelude/Show.idr` -- `Show Char`'s own
  multi-character escaping (`showLitChar`).
- `idris2-src/src/Libraries/Utils/String.idr` -- `stripQuotes`.
- `rc2/support/rc2/idris2rc2_numeric.c` -- rc2's own runtime Cast
  implementations (`idris2rc2_cast_Char_to_string`, the
  `Double -> String` formatter, and the `String -> Integer/Int*/Double`
  casts, which share one parser).
- `rc2/tests/Test168NumericEdge/StringToNumber.idr` -- the table above, for
  every target type, with the type checker's own answers as proofs.
- `rc2/tests/Test168NumericEdge/CastMatrix.idr` -- header comment documents three
  upstream RefC-runtime bugs found while investigating this area
  (`idris2_cast_Double_to_Int8` missing entirely, `idris2_cast_String_to_*`
  defined with a capital S while RefC's own compiler emits calls to
  the lowercase form, `idris2_negate_Double` typo'd as
  `idris2_nagate_Double`) -- none of these are rc2 bugs.
- `rc2/tests/Test17ConstFold.idr` -- regression tests confirming all
  three directions above stay unfolded.
- `rc2/src/Compiler/RC2/Opts/InlineCExp.idr` -- `allLiteralArgs`/
  `hasUnfoldableConst` reuse `safeConst`; any change to `Db`'s
  treatment there has to keep the gcc `-Werror=overflow` guard working.

## Verification methodology (if reopening this)

1. **`Char -> String`**: first confirm whether upstream's `castString`
   `Ch` case (or `stripQuotes`) has been fixed to handle multi-character
   escapes correctly. If so, port the fix's reasoning, don't just widen
   `foldableOp` -- re-derive from `Show Char`'s current escaping rules
   whether every codepoint now round-trips correctly through
   `show`+un-escape, not just ASCII printables.
2. **`Double -> String`**: this can't move without first revisiting
   `safeConst`'s `Db` exclusion project-wide (it excludes `Db` from
   every PrimFn, not just Cast) -- that's a bigger, separate decision,
   scoped in the "`Double` arithmetic ..." section above. If ever taken
   up, mind that a compiler built by another backend would fold with that
   backend's `show`. To check a change to the formatter, compare it with
   `number->string` on many bit patterns, not only on single examples.
   The arithmetic/comparison/`Sqrt`/`Floor`/`Ceiling`/`int -> Double`
   subset needs no such sweep (IEEE-exact both sides); the
   transcendentals do (host `libm` vs target `libm`).
3. **`String -> Integer/Int/Double`**: the two answers now agree, but a
   fold would stop the compiler where the type checker stops
   (`cast "1e400"` to `Integer`), and in a compiler built by another
   backend it would use that backend's rule. To check a change to the
   parser, compare it with `string->number` on random strings, as
   `StringToNumber` does for a fixed list.
4. `--directive dumprcexpr` (see `rc2/doc/reading-the-ir.md`) on any
   repro confirms whether a given `Cast` folded (`RPrimVal`) or stayed
   a runtime `op cast-...` -- the fastest way to check `foldableOp`'s
   actual behaviour without reading generated C.

## `Int` folds like `Int64` (2026-09-26)

Upstream's `foldableOp` refuses `Cast IntType _` and `Cast _ IntType`,
and rc2's `safeConst` used to refuse every `I` operand: `Int`'s width is
backend-dependent. In rc2 it is not -- `Int` is C's `int64_t`, emitted
exactly as `Int64` is (`nativeCType`, `isSigned`, `intBits`, the
`idris2rc2_ediv_i64`/`emod_i64` pair), and `getOp` evaluates `I` and
`I64` alike (64-bit wraparound, Euclidean `div`/`mod`, low 64 bits of an
`Integer` on a cast) -- so both exclusions are gone and `Int` folds the
way `Int64` always has. Every direction the sections above exclude stays
excluded by `intKind` alone.

That alone didn't reach the common case: an `Int` literal is
`fromInteger n`, i.e. `cast-Integer-Int` of an `Integer` literal, and a
literal that was not an immediate was let-bound by `RC.idr`'s `bindOne`
instead of being an `RCConst`, so the cast had no constant to read.
ConstFold then kept such literals in a separate table, `Env.bigLits`,
whose `let` stayed for ownership (`const-con-fold.md`'s Bug #2). Such a
literal is now a read-only GMP static, so `bindOne` makes it an
`RCConst` like any other and the cast reads it directly.
`Test91IntConstFold` checks each folded value against the same
computation done at run time.

`i + 1000` on `Int` in a loop used to build and cast the `Integer`
`1000` on every iteration: `tests/bench/BenchStructReturnNative.idr` went from
864 ms and 20M allocations to 54 ms and 35.
idris2-missing-containers runs 10.36 s -> 9.69 s (6.5% faster; the
generated C builds 4 `Integer` literals instead of 12), and idris2-lsp's
final IR has 211 `cast-Integer-Int` ops instead of 416.

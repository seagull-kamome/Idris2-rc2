# `CExpr:` -- a C expression as a `%foreign` target

`"CExpr:<expression>,<lib>,<header>"` binds a declaration to a C
expression or constant instead of a function name, so a macro, a
constant or a one-line expression needs no C shim.

```idris
%foreign "CExpr:O_CREAT,libc,fcntl.h"
prim__oCreat : Int32

%foreign "CExpr:abs($1),libc,stdlib.h"
prim__abs : Int32 -> Int32

%foreign "CExpr:(($1) > ($2) ? ($1) : ($2))"
prim__max : Int -> Int -> Int

%foreign "CExpr:srand($1),libc,stdlib.h"
prim__srand : Bits32 -> PrimIO ()

%foreign "CExpr:mpz_add($r, $1, $2),libgmp,gmp.h"
prim__integerAdd : Integer -> Integer -> Integer
```

Implementation: `Compiler.RC2.ForeignSpec` (parsing and checking),
`Compiler.RC2.Emit.Foreign` (`ffiRawCall`, `emitGenericForeignWrapper`).
Tests: `rc2/tests/Test118FFI/FFICExpr.idr`, its `check.sh` and
`CExprErrors/`. In `rc2/tests/Test119FFINoRefc/`, `CExprPriority.idr`
checks tag priority and `FFIInteger.idr` exercises GMP arguments and
results. Its `check.sh` checks the generated `$r` calls.

## Options

The text after `CExpr:` is split at top-level commas. The first option
is the expression template. The second is the library and the third the
header file, exactly as for `"C:"`: the header is `#include`d and the
library linked (`libfoo` becomes `-lfoo`). Both are optional.

The header field may name several headers separated by `;`, e.g.
`"CExpr:O_CREAT|S_IRUSR,libc,fcntl.h;sys/stat.h"`. Each name is trimmed,
empty pieces (a trailing `;`) are ignored, and every distinct name becomes
one `#include <...>` line. Names are compared exactly (case-sensitive, no
path normalisation: `a.h` and `./a.h` are different), so a header repeated
within a field, or named by several declarations (alone or in lists, under
any tag), is included once. A name containing whitespace, `<`, `>` or `"` is
a compile error. The `;` is special only in this field: in the expression
it is ordinary C text (`({ a; b; })`); only top-level commas separate options.

The library field may name several libraries the same way, e.g.
`"CExpr:uring_helper($1),libidris2rc2_foo;liburing,foo.h"`: a shim library
and the library it needs. The pieces are trimmed, empty ones and repeats are
dropped, and every distinct name that starts with `lib` becomes one `-l` flag
of the link command (`libfoo` is `-lfoo`; a version hint after a space, as in
`"libc 6"`, is ignored; a name that does not start with `lib` is not linked).
A program that uses a declaration therefore links what it needs without
`IDRIS2_LDFLAGS`/`IDRIS2_LDLIBS`. A name that is linked may contain only
letters, digits and `_ . + -` after `lib` (and the same, with white space, in a version
hint): the name goes to the C compiler as the argument `-l<name>` of a shell
command, and anything else (a quote, a backtick, `$`, `/`, white space inside
the name, a non-ASCII letter, a bare `lib`) is a compile error. A name that
does not start with `lib` is neither linked nor checked, so a misspelt `Libfoo`
is ignored. The options are counted after the expression (or the function name of
another tag): with one, it is the library and there is no header; with two, the
library and the header; with three or more, the library and the header option are
both ignored (`libList`/`headerList`, `ForeignSpec.idr`).

Compatibility: upstream and RefC read the header field and the library field as
ONE name each, so a declaration that must also compile on RefC keeps a single
header and a single library in its `"C:"` alternative and uses `CExpr:`/`RC2:`
(which RefC ignores) for the multi-header and multi-library form.

Include order: the includes are emitted in alphabetical order of the
header names (not first-occurrence order), after `idris2rc2_runtime.h`.
Headers should therefore be self-contained; a header that needs another to
be included before it must include that one itself.

Splitting respects nesting of `()`, `[]` and `{}` and C string and
character literals (with backslash escapes), so commas inside a macro
call, a string literal or a character literal do not split. Options are
trimmed. Unbalanced brackets and unterminated literals are compile
errors. The split applies to every tag rc2 accepts (`CExpr:`, `RC2:`,
`RefC:`, `C:`, `C__collect_safe:`), replacing upstream's comma-only `parseCC`. `C:`, `RefC:` and `RC2:` strings parse as before (no existing one
contains brackets or quotes), and only the chosen string of a
declaration is examined. A `:` after the first one (as in
`?:`) is part of the expression.

## Placeholders

| text | meaning |
|---|---|
| `$1`, `$2`, ... `$10` | the declaration's arguments, 1-based, any number of digits |
| `$r` | the `Integer` result's out-parameter (an `mpz_t`), see "Integer results and arguments" |
| `$$` | a literal `$` |

A trailing `%World` of an `IO`/`PrimIO` type is not an argument and does
not count. An unused argument is allowed, and the same `$N` may appear
several times (the argument's marshalled expression is simply repeated;
it is a read, or a pure computation, so it is not evaluated for effect).
`$0`, `$N` beyond the argument count and a `$` followed by none of a
digit, `r` or `$` are compile errors naming the declaration. (`$r` is
taken greedily: `$result` is `$r` followed by `esult`.)

Placeholders are replaced textually, also inside string literals in the
template.

## Parenthesisation

Each placeholder is replaced by the already-marshalled argument
expression wrapped in parentheses (`$1` becomes `(v123)` or
`((idris2rc2_to_i32(v123)))`), so an argument can never change the
precedence of the expression it is substituted into. The whole
expression is emitted in parentheses when it is used as a value, and as
a bare statement (`expr;`) for a `PrimIO ()` declaration.

It is recommended to wrap the whole expression of a declaration in one
outer pair of parentheses (`CExpr:((int)send(...))`, `CExpr:(EPOLLIN)`),
so that a malformed neighbouring option cannot turn into a confusing C
syntax error.

## Results and types

Arguments are marshalled by their Idris types and the result is packed
(or kept native, in a dual-ABI worker) exactly like the result of a
`"C:"` call: `Int32` narrows, `String` becomes `const char *`, `Ptr`
types are `void *`, `Char` is `char`. `CFBuffer` arguments are unwrapped
to the flat data pointer, like `"C:"`.

The expression must produce a value of the C type the Idris type maps to
(`PrimIO ()` may be any expression).

No prototype is emitted for a `CExpr:` declaration; the header option is
the only way to make macros and functions visible.

## Integer results and arguments

An `Integer` result is a GMP out-parameter, not a C return value. Where
`"C:"` prepends the out-parameter to the argument list of a function,
`CExpr:` has no call to prepend it to, so the template places it with
`$r`, valid only when the result type is `Integer` or `PrimIO Integer`:

```idris
%foreign "CExpr:mpz_add($r, $1, $2),libgmp,gmp.h"
prim__add : Integer -> Integer -> Integer

%foreign "CExpr:mpz_set_si($r, (long)($1)),libgmp,gmp.h"
prim__fromInt : Int -> Integer

%foreign "CExpr:mpz_pow_ui($r, $1, (unsigned long)($2)),libgmp,gmp.h"
prim__pow : Integer -> Int -> Integer
```

rc2 allocates a fresh `IDRIS2RC2_Integer` first, replaces each `$r` by
its `mpz_t` member (`retVar->v`), emits the expression as a bare
statement (its value, if any, is discarded) and returns the allocated
Integer, normalised to an immediate when it fits, exactly as for `"C:"`.
`$r` may appear any number of times and anywhere in the template (for
example `(mpz_set_si($r, 3), mpz_mul($r, $1, $r))`). It is *not*
wrapped in parentheses like `$N`: `retVar->v` is a postfix expression, so
its context cannot change its meaning, and it stays an array for
`sizeof` and for the decay to `mpz_ptr` at a call. There is only this one
out-parameter; a function with two (`mpz_tdiv_qr`) needs a shim.

An `Integer` argument `$N` is the argument's `mpz_t` (an
`mpz_ptr`, immediates included) exactly as for `"C:"`, parenthesised like
every placeholder. The callee must only read it.

An `Integer` result without `$r`, and `$r` in a declaration whose result is
not an `Integer`, are compile errors. A GMP function that returns a value
(`mpz_get_si`, `mpz_sgn`, `mpz_cmp`) is declared with the matching result
type and takes `Integer` arguments; wrap it in Idris to build an
`Integer`:

```idris
%foreign "CExpr:mpz_sgn($1),libgmp,gmp.h"
prim__sgn : Integer -> Int
```

rc2 never converts such a value into an `Integer` for you.

## Limits

- Other backends ignore `CExpr:`. A declaration that must also build
  with another backend carries that backend's own tag as well:

  ```idris
  %foreign "CExpr:abs($1),libc,stdlib.h"
           "C:abs,libc,stdlib.h"
           "scheme:abs"
  ```

## Priority

`CExpr:` is looked up first, before `RC2:`, `RefC:`, `C:` and
`C__collect_safe:`, whatever the order of the strings in the declaration.

`C__collect_safe:` is Chez's tag for a C call that may block (Chez
collects only when every thread is at a safe point, so it marks the
calling thread as one while the call runs). rc2 has no collector to let
run and holds no lock across a C call, so it compiles the string as the
same call as `C:`. It comes last: a declaration that has both keeps its
`C:` string. Libraries that give a blocking call only this tag (posix's
`read`, `write` and `poll`, linux's `epoll_wait`) get past the "no
implementation" error. A string of this tag with a library and no header,
as posix gives them, still needs the C prototype from somewhere: rc2
writes none for a header-less declaration (as RefC), and gcc 14 rejects
the implicit declaration.

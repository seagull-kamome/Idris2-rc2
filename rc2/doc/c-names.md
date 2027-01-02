# The C name of an Idris name

`Compiler.RC2.Emit.Util.cName` gives every Idris name a C identifier. Two properties matter:

- **No two names get the same one.** Otherwise the C doesn't compile (`redefinition of ...`), for a
  program that is fine.
- **It depends on the name alone.** With `--inc rc2` a module is compiled without seeing what the others
  define, so the caller and the definition have to come to the same C name on their own. Adding a number
  where two names clash would not do: another module can't see that they do.

A C name can be read back from left to right, which is why no two are the same.

## The rules

| In the Idris name | In C | Example |
|---|---|---|
| a letter or digit (ASCII) | itself | |
| between two parts of a namespace, or after the last | `_` | `A.B.g`: `A_B_g` |
| `_` | `__` | `f_tick`: `f__tick` |
| another ASCII character | `_` and its word (`symbolWord`) | `f'`: `f_tick`, `-`: `_minus` |
| a character that isn't ASCII | `_u`, its code in hexadecimal, `_` | `fé`: `f_u00e9_` |
| before the number of a generated name | `_` | the first lambda in `f`: `f_0` |
| `.x`, a record's projection | as `.` and `x` | `_dotx` |

In a name that starts with a capital or a character that isn't ASCII, and in every part of a namespace, each of
the three in the middle starts with `_0` instead, and `_` is `_0_`:

| In the Idris name | In C |
|---|---|
| the namespace `A_B` | `A_0_B` |
| `B'` | `B_0tick` |
| `あ` | `_0u3042_` |

That is because such a name can have a `_` and another name after it. Without the `0`, `A.B'` and the function
`tick` of the namespace `A.B` would both be `A_B_tick`, and `A_.g` and `A._g` both `A___g`. No name starts with a digit, so
`_0` and a letter or `_` can't be the start of another name; a generated name's number runs to the end.

A name outside any namespace is not the program's: it is a C function's (`Emit.Foreign`), or one a pass made
from a C name, like `idris2rc2_worker_Main_f__0`. Such a name stays as it is if it is a C name already.

The functions of the runtime that stand for an external primitive (`idris2rc2_Data_IORef_prim__newIORef`) have names
of their own, which `Emit.idr`'s `RExtPrim` case writes.

## Before

`_` was `_`, `-` was `__`, a space `_`, and a character that isn't ASCII `u` and its code. So these pairs had one C name:

- `f'` and `f_tick`, and the same for every other symbol with a word;
- a lambda inside `f`, which becomes a function of its own, `f_0`, and a function `f_0` of the module;
- `P_Q.g` and `P.Q.g`;
- `あ` and `u3042`.

An object that an older rc2 made with `--inc rc2` has the old names, so libraries built that way have to be built
again.

## Tests

`tests/Test238CNames` has all four pairs in one module, called from another, built both as a whole program and with
`--inc rc2`. `tests/unit` (`CNames`) writes out some names and checks that about 26,000 short ones, made of the pieces
that used to run together, have different C names.

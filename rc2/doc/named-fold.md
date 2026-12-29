# Folding constants in the inlining (`Compiler.RC2.Opts.NamedFold`)

On by default; `--directive noconstfold` turns it off with the rest of the constant folding.

## The problem

`prim__codegen` is the literal `"rc2"` from the first stage on (directives.md, section 9),
but `codegen == "rc2"` is not an operation there: `==` is a method of `Eq String`, which
`InlineCExp` inlines. Once it has, the body reads

```
(%case (==String ["rc2", "rc2"]) [(%constcase 0 "other")] Just "native")
```

and stayed so up to `ConstFold`, on `RCExp`, after the lambda lifting. In between, the
inlining sized each body with the branch that is never taken, and copied it into the
callers.

`ConstFold` runs on `RCExp` because it was written before rc2 had any stage on the named
case trees. Part of what it does needs `RCExp`: the statics of constant constructors and
closures (`RCConstCon`, `RCConstPartial`) name lifted functions, and `RCmpCase` exists only
there. Folding an operation or a `case` on a literal does not.

## The pass

`InlineCExp` rewrites each definition, callees first: it inlines into the body, then
collapses a `case` of a `case`. `NamedFold` runs in between, on the body the inlining
gave, so a caller judges the folded body, and a collapse meets the literals it left.
It folds:

- an operation whose operands are literals, by `ConstFold.constFoldOp`, so with the same
  exclusions (`believe_me`, a `Double` operand, the casts in cast-fold-scope.md);
- a `case` on a literal, when every alternative is of the scrutinee's type (otherwise
  the representations disagree, and taking the default would be wrong), and an `Int`
  0/1 on `Bool` alternatives (below);
- a `case` on a constructor whose fields are literals or erased: the fields are
  substituted into the alternative, never bound by a `let`, which could capture a name
  another field reads;
- a `let` of a literal or an erased value, substituted into its body;
- a `let` of a string or of a constructor of literals stays (each use of a string literal
  is a static of its own, and a constructor would be built at each use), but an
  operation or a `case` on its name is folded, and the `let` goes when its body is
  then a literal. The inlining binds each argument so (`let rc2inlArg = Just 7`), so
  without this a `case` on an argument is never folded.

A name is only substituted where it is in scope: a lambda, a `let` or an alternative
that binds the same name hides it.

A result past the bounds of static-eval.md (a string of 4,096 characters, an `Integer`
of 2^256, a shift of more than 256 bits) is left as the operation.

The rules (`foldConst` for an operation, `constAlt` and `conAlt` for the branch a
`case` takes) are exported: `StaticEval` folds by the same ones. A `case` on a
constructor whose alternative has another number of fields is left as it is, in both.

## An `Int` 0/1 as a `Bool`

Upstream's natHack makes `==` on `Nat` a bare `==Integer`, whose result is an `Int`
0/1, and upstream's constant folding makes it `I 0` or `I 1` when both sides are
literals. Used as a `Bool` (`if count == 0 || ... then`), it is the scrutinee of a
`case` whose alternatives are `B8`, and the rule above left it. `ConstFold.asAltConst`
matches an `I 0`/`I 1` against alternatives that are all `B8` as `B8 0`/`B8 1`: both are
the same immediate at run time (immediate-ints.md), so the branch is the one the C would
take. Any other `Int`, or alternatives of mixed types, still stay. `ConstFold` and
`PushCon` match a constant by the same function (const-caf-fold.md, "Identities").

The shape needs `count` to be a literal first, which `StaticEval` makes of a constant
CAF (`count = length entries`). lambda-rogue had two such `case`s (`update` of
`PaletteNext` and `PalettePrev`; its final IR goes from 89,415 to 89,405 lines), `rc2-norepl`
none: its C and IR, and those of the 31 benches, do not change (#464).

## Measured

rc2-norepl, the same input, master and this pass:

| | master | NamedFold |
|---|---|---|
| C | 79,156,023 bytes | 79,148,347 bytes |
| IR | 568,691 lines | 568,576 lines |
| Inlining | 1.87 s | 1.96 s |

Of the 31 benches, 5 have smaller C (`BenchKnownCon` 5,024 to 4,568 bytes); the rest
differ only in the numbering of their locals. Most of what this folds `ConstFold` folded
later anyway: what changes is what the inlining sees, not the code it ends with.

The C test `refc-suite/callingConvention` needs an argument that is not a literal;
its `cast (String.length "hello")` is now folded, so it reads the number of arguments.

## Tests

- `Test200NamedFold`: in the named dump, the constants the inlining exposes
  (`codegen == "rc2"`, arithmetic, a `let`, a `case` on `Just 7`, two strings) are
  literals; a `Double` operation, an `Integer` past the bound and a string past 4,096
  characters stay; with `noconstfold` the comparison stays and the output is the same.
- `Test207NamedFoldIntBool`: no `case` on an `Int` 0/1 with `Bool` alternatives is left
  in the named dump.
- `unit` (`namedFold`): the shapes the inlining does not make: a name hidden by a
  lambda, a `let` or an alternative, a `case` with no alternative or of another type,
  an `Int` 0/1 and an `Int` 2 on `Bool` alternatives, the world token, a string kept bound.

## Not done

- `elem` over a constant list (`isWindows`) is a recursive function; folding it is
  evaluating it, which `StaticEval` does for a CAF by default (static-eval.md).

# Folding constants in the inlining (`Compiler.RC2.NamedFold`)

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
  the representations disagree, and taking the default would be wrong);
- a `case` on a constructor whose fields are literals or erased: the fields are
  substituted into the alternative, never bound by a `let`, which could capture a name
  another field reads;
- a `let` of a literal or an erased value, substituted into its body. A string stays
  bound: each use of a string literal is a static of its own.

A result past the bounds of static-eval.md (a string of 4,096 characters, an `Integer`
of 2^256, a shift of more than 256 bits) is left as the operation.

## Measured

rc2-norepl, the same input, master and this pass:

| | master | NamedFold |
|---|---|---|
| C | 79,156,023 bytes | 79,149,785 bytes |
| IR | 568,691 lines | 568,589 lines |
| Inlining | 1.86 s | 1.91 s |

Of the 31 benches, 4 have smaller C (`BenchKnownCon` 5,024 to 4,584 bytes); the rest
differ only in the numbering of their locals. Most of what this folds `ConstFold` folded
later anyway: what changes is what the inlining sees, not the code it ends with.

The C test `refc-suite/callingConvention` needs an argument that is not a literal;
its `cast (String.length "hello")` is now folded, so it reads the number of arguments.

## Not done

- `elem` over a constant list (`isWindows`) is a recursive function; folding it is
  evaluating it, which `StaticEval` does (static-eval.md).

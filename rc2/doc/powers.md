# Building successive powers in one walk

`Data.Fin.List.allFins` and the corresponding `List1` and `Vect` definitions
apply the same function to the entire recursive result. The same pattern
occurs in user definitions.

```idris
upTo : Nat -> List Nat
upTo Z = []
upTo (S k) = 0 :: map S (upTo k)
```

For four elements, the three nonempty maps apply `S` once, twice and
three times. Only three of those six applications are needed. The first
call emits zero. A worker carries the previous element and emits its
successor on each nonempty branch. The recursive call now occupies the
last field of a constructor, so [TRMC](trmc.md) can turn it into a loop.
For a result of length n > 0 this reduces n(n−1)/2 applications to n−1.
The cost of each application still depends on the function and its input.

## What qualifies

`Compiler.RC2.Opts.Powers` runs before `InlineCExp` in both whole-program
and incremental compilation. At this point the callee and the argument
that contains the self-call are still visible. The pass recognises a
structural map by its definition, including one imported from another
module. It also recognises the Prelude's `mapAppend [<]` form directly,
as in [ListDivert](list-divert.md). Any initial elements would change
the result. This rule works with the default directives.

* A single recursive branch prepends a seed to the mapped recursive
  result. Other branches may skip an element, stop or return a singleton
  with the same seed. Check the constructor tags at every end.
* The seed and step may read only parameters passed unchanged on every
  recursive call, including calls that skip an element. A counter read
  by the step would change the sequence.
* Repeating the same expression can repeat an effect. Check the seed,
  step body, branch tests, let bindings and recursive arguments for
  calls and trapping operations. The step must be a visible lambda.
  An explicit crash in the step is allowed only for a producer known to
  terminate. Otherwise moving the step before the remaining recursion
  could turn divergence into a crash. The empty branch never applies
  the step, and the first element requires only the seed.

### Comparisons before inlining

```idris
upInt : Int -> List Nat
upInt n = if n <= 0 then [] else 0 :: map S (upInt (n - 1))
```

Here the branch test can still call the `Ord Int` method. Powers checks
the actual arguments, including an `Integer` literal cast to `Int`, and
looks up the called definition as it does for a map. The call must be
saturated. Its body must be a constant case with a default, with a
call-free, nontrapping test and results in every arm. The call stays
in place. Its name alone tells us nothing about its effects.

This check says nothing about termination of `upInt`. The successor
step is safe even without a termination proof. A step that can crash
still needs that proof.

## Checking the rewrite

Use `--directive dumpnamed` to see the `rc2_powers_` workers. Later passes
can inline them, so a module's `.rcexpr` may already have the loop in
the original function. Compare with `--directive nopowers`. Rebuild
the module defining the producer when changing the directive.

From `rc2/tests` run `bash verify.sh --skip-build --only 230 --valgrind-all`.
`Test230Powers` checks the workers, unchanged definitions, repeated trace
output, a step failing at the fifth element and a 300,000-element run.

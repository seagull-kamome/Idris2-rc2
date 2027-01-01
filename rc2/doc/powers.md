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
structural map by its definition. In incremental builds, a map from
another module must be `public export` or `%inline`. Idris includes these
bodies in the module's interface hash. A plain `export` can change its
body without rebuilding the caller, which must keep calling it.

The pass also recognises the Prelude's `mapAppend [<]` form directly,
as in [ListDivert](list-divert.md). Any initial elements would change
the result. This rule works with the default directives.

* A single recursive branch prepends a seed to the mapped recursive
  result. Other branches may skip an element, stop or return a singleton
  with the same seed. Check the constructor tags at every end.
* The seed and step may read only parameters passed unchanged on every
  recursive call, including calls that skip an element. A counter read
  by the step would change the sequence.
* Repeating the same expression can repeat an effect. Check the seed
  and the step body for calls and trapping operations. The step must be
  a visible lambda.

### What may call

```idris
upInt : Int -> List Nat
upInt n = if n <= 0 then [] else 0 :: map S (upInt (n - 1))
```

Here the branch test still calls the `Ord Int` method. Branch tests, let
bindings and recursive arguments may call anything, because the rewrite
does not touch them: each one runs as often as before and in the same
order. Only the steps move, from after the last test to between the
tests. A step that always gives a value cannot show where it ran, so
no look at the called functions is needed, nor a proof that `upInt`
terminates.

A step with an explicit crash can show it. Before the rewrite, every
test had run and the producer had finished when a step failed. So such
a step needs a producer that is known to terminate, and whose tests, let
bindings and arguments are free of calls and trapping operations. The
empty branch never applies the step, and the first element requires
only the seed.

## Checking the rewrite

Use `--directive dumpnamed` to see the `rc2_powers_` workers. Later passes
can inline them, so a module's `.rcexpr` may already have the loop in
the original function. Compare with `--directive nopowers`. Rebuild
the module defining the producer when changing the directive.

From `rc2/tests` run `bash verify.sh --skip-build --only 230 --valgrind-all`.
`Test230Powers` checks the workers, unchanged definitions, repeated trace
output, a step failing at the fifth element and a 300,000-element run.

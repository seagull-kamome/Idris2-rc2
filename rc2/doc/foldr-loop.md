# A `foldr` whose step returns a function (`Compiler.RC2.Opts.FoldrLoop`)

On by default; `--directive nofoldrloop` turns it off.

## The problem

`for_`, `traverse_` and `sequence_` are folds from the right:

```idris
traverse_ f = foldr ((*>) . f) (pure ())
foldr c n (x :: xs) = c x (foldr c n xs)
```

`*>` is strict in its second argument, so in `IO` the actions of the whole list were built,
one stack frame per element, before the first ran: `for_` over a list of about 130,000
elements overflowed an 8 MB stack. The recursive call is an argument of `c`, no
constructor, so TRMC (`trmc.md`) does not apply.

## The pass

In `IO` the fold's result is a function, waiting for the world. For any step `c` whose two
arguments only leave a closure,

```
foldr c z xs  =  \w => loop z xs w

loop z []        w = z w
loop z (x :: xs) w = c x (loop z xs) w
```

where `loop z xs` is a partial application, built in constant time: nothing is done for
the rest of the list until the step applies it. `applyFoldrLoop` makes one such function
per step function, with the step's constant captures and a constant `z` built in and the
others as parameters, and `partial loop missing= 1 [.., xs]` replaces the call (`missing= 2` for
a `partial foldr .. missing= 1` that has no list yet).

It knows nothing of `IO`: the early inline that follows splices the step into the loop and the
known closures it applies resolve, which for `IO`'s `*>` leaves

```
let act = apply f [x]
let _ = apply act [world]
call loop [.., xs, world]
```

that is, `go (x :: xs) = do f x; go xs`, which `Loop` turns into a jump. `tailCallsOfLoops`
removes the `let y = loop .. in y` around that call, which `Loop` would not see as a tail call.

### Which steps

A known closure (`partial c missing= m caps`, constant or bound in the same body) with
`m >= 3`: two arguments cannot do anything yet; or `m = 2` where `c` is in
`ArityRaise.closurePlan`. Each returning path must produce a closure. The last
argument of a step is the accumulator. Keep the guard against using it in a
`let` value before the closure, and exclude steps that name the world.

The step may still call `f x` in `(*>) . f` to build an action. This work runs once
per execution of the action. Applying the general arity-raising check here would
reject the call of an unknown `f` on a boxed element. `Test213FoldrLoop` would
then build a chain of actions and exhaust the stack.

`Maybe`, `Either` and `List` have steps that return a constructor, so they are not touched.

### Which folds

`Foldable List`'s `foldr`, and `Data.Vect`'s, which is `foldrImpl c z id xs`: a `Vect` is a list
at run time. Both are found by name through functions that only forward their
parameters, which is what a dictionary's method is. `SpecClosure` has by then renamed the calls of
`foldrImpl`, so the forwarders are read from the program before it.

## Why not on the named case trees

There `for_` is still a call with two dictionaries, `Applicative` and `Foldable`. In a function written
for `HasIO io` the first is taken out of a parameter, and nothing says it is `IO` until
`SpecConstCon` has cloned the function for its dictionary (`constant-constructor-specialization.md`). A pass before
lambda lifting would only see the uses at `IO` itself. After the specialisation both look
the same, and the arity of the step says what a dictionary would have been matched for.

## What is not covered

- **A dictionary only known at run time**, as in a function that takes one out of a data type:
  the step is not known.
- **An incremental build** (`--inc rc2`): the bodies of `for_` and `traverse_` are in another module, so
  they are neither specialised nor inlined, and nothing changes there.
- **A step that uses the result of the rest**: `State` and `StateT` rebuild the pair it returns, and
  `traverse` keeps its results. A `StateT` fold does go through a loop function, but the call in it is
  no tail call, so its depth stays the list's ("Measured"). `Maybe` and `Either` are as before too.
- **A `foldr` called with a known closure in the source**, `foldr (\x, act => f x *> act) (pure ())`: `SpecClosure` has
  already made a clone of `foldr` for it, which still recurses first.
- With `nospecconstcon`, `noconstfold`, `noearlyinline`, `nolateinline` or `notinyinline` the step is not resolved
  or not spliced, and a long list overflows as before.

## Measured

A 100,000-element list walked 500 times, each action a `modifyIORef` (user time, median of 3, on
a noisy 4-core machine):

| | `nofoldrloop` | default |
|---|---|---|
| `for_ xs f` | 2.89 s | 2.02 s |
| `sequence_ (map f xs)` | 3.10 s | 2.10 s |

`rc2-norepl` builds in the same time (297 s and 298 s, the pass 0.7 s of it) to the same size (12.20 MB
of text): the compiler's own traversals are in `Core`, which has loops of its own.

A `State` fold of additions broke at about 74,000 elements on an 8 MB stack before and breaks at about 65,000
now; the same fold of 50,000 elements takes about half the time.

Test: `Test213FoldrLoop`.

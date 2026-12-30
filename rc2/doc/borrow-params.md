# Borrowed parameters (`Compiler.RC2.Opts.BorrowParams`)

Disable with `--directive noborrowparams`.

## What it does

A worker that only reads its Boxed arguments (a derived or hand-written `==`, a `compare`, a
lookup test) takes them borrowed: the caller keeps the reference for the whole call. Its body then
has no `dup`, no `drop` and no uniqueness test, however deep it goes into the arguments, because a
field of a borrowed value is borrowed with it. Before:

```
def {idris2rc2_worker_Main__eq_eq_Eq_Ty:1}  (fun args= ["v28:Boxed", "v29:Boxed"] ret= Native Bits8 worker=True)
  ...
    Main.Arr [datacon] tag= Just 1 args= [v32, v33] ->
      reuseOffer v28 dupOnShared= [v32, v33]
      releaseReuse v28
      ...
```

After, with the caller releasing what it lent for the last time:

```
def {idris2rc2_worker_Main__eq_eq_Eq_Ty_borrowed:1}  (fun args= ["v28:Borrowed", "v29:Borrowed"] ret= Native Bits8 worker=True)
  ...
    Main.Arr [datacon] tag= Just 1 args= [v32, v33] ->
      case v29 of
        Main.Arr [datacon] tag= Just 1 args= [v34, v35] ->
          let v36 : Native Bits8 =
            callRep {..._borrowed:1} ["Borrowed", "Borrowed"] -> Native Bits8 postDrop= [] [v32, v34]

  callRep {..._borrowed:1} ["Borrowed", "Borrowed"] -> Native Bits8 postDrop= [v236] [v202, v236]
```

## Which functions

A worker (`DualABI`) qualifies when it returns a native value, has a Boxed parameter, and its body
is made only of `case`, `cmp`, native ops, loops, `let`s and direct calls, where a Boxed value is

- scrutinised, compared or read by an op;
- bound to a Boxed `let` or loop parameter;
- passed at a Boxed position of another worker that qualifies.

The last rule makes it a greatest fixed point over the call graph. Everything that could keep, build
or hand over a reference rules a body out: a constructor, a closure, an `apply`, a `force`, a boxed
call, an FFI call, a Boxed result. That is why it does not collide with reuse: a `reuseOffer` in such a
body has no constructor to claim it, only a `releaseReuse`.

A value that would be boxed for the call alone (a native local, a `Double` literal, an `Int64` out of
the immediate range) cannot be lent: nobody would free the box. A body that lends one does not qualify,
and a caller that has one calls the owning worker as before.

## The twin

The body moves to a twin named `<worker>_borrowed`, whose parameters have the `Rep` `RBorrowed`: an
`IDRIS2RC2_Value *` like `RBoxed` in C, without ownership in the IR. The worker stays as an owning entry that
calls the twin and drops its arguments, for its Boxed entry (closures) and for the calls above; dead
code elimination removes it when nothing calls it. A worker that nothing calls directly gets no twin.

A call to a twin lists in its `postDrop` the arguments it owned. A caller that keeps an argument had a
`dup` in front of the call. Keep that `dup` there until `BorrowParams` has added the `postDrop`.
For example, in `t == u` followed by `t == t` with later uses of `t`, merging all increments at
the first call would leave two drops at the second. Run only cancellation before `LeafTail`.
After `DeadVars`, `DupMerge` cancels adjacent pairs again before merging the remaining increments.

## Where it runs

After every pass that decides a reuse (`Reuse` and its re-check), a loop (`Loop`, `MutualLoop`), a native
argument (`DualABI`) or a direct call (`LeafTail`): what decides borrowing is only settled then
(`borrow-inference.md`). Before the cancellation sweep and `StackCon`: a borrowed parameter never lets a
constructor escape, so one built only to be lent goes on the stack (`stack-con.md`), and the fields of a
borrowed value stay borrowed in a join point (`join-points.md`).

`tools/rcexpr-lint` checks that a `Borrowed` local is never dropped or consumed, and that the caller
still releases what it owned.

## Measured

`rc2-norepl` built by rc2 with and without the pass (2026-12-27, 236 twins in 11,800 definitions), CPU time:

| | without | with | |
|---|---|---|---|
| build `prelude` (median of 9) | 2.78 s | 2.50 s | -10% |
| build `base` (mean of 2) | 35.9 s | 32.8 s | -9% |
| generate its own C (one run) | 105.1 s | 94.2 s | -10% |
| executable | 13,742,160 bytes | 13,749,600 bytes | +0.05% |

The `.ttc` files are the same. The programs of `rc2/tests/bench` do not change beyond the noise: few of them
compare trees.

The static counts of `borrow-inference.md` put borrowing at about 1% of the instructions, and it was not
built for that reason. They count places in the IR, while a few read-only functions run far more often than
the rest: `compare` on `Core.Name` alone did 14% of the `dup`/`drop`s of the `prelude` build.

## What is left

- A comparison called through an `Ord` or `Eq` dictionary (`Data.SortedMap`) is a closure call, which owns
  its arguments.
- A function that returns one of the values it reads (`lookup`) keeps owning its arguments. A prototype
  that borrowed them too (37 functions more on `rc2-norepl`) changed the time by less than the noise.
- A group `MutualLoop` merged whose result stays Boxed has no worker, so it does not qualify: a `compare` that
  tail-calls the one on lists and back.

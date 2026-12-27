# Borrow inference: measured and shelved (2026-10-07, numbers of 2026-10-14)

> A narrow form is in rc2 since 2026-12-27: `borrow-params.md`, workers that only read their arguments. The
> counts below are of places in the IR; the few functions that form covers run far more often than their share
> of places, and it gained about ten times what the last section predicts for borrowing as a whole.

Moved from `TODO.md`, which keeps the conclusion. (Japanese: `ja/borrow-inference.md`.)

An inference that makes read-only arguments borrowed, to cut `dup`/`drop`, was examined.

- **Inferring before annotation (the pre-RC IR) does not fit rc2.** Most of the facts that decide borrowing
  (constructor reuse in `Reuse`, loop conversion in `MutualLoop`/`Loop`, the arguments `DualABI` makes native,
  `LateInline`) are settled after annotation, so the inference could only guess conservatively. On idris2-lsp it
  borrowed 5.9% of the arguments and cut the callers' `dup`s by 0.6%. Predicting whether a tail call becomes a
  loop is dangerous, so that is not done. The diagnostic code was set aside as
  `tmp/BorrowMeasure_preannotate.idr`.
- **Counting after annotation (the final IR)** with `tools/rcexpr-lint --borrow-stats` (an argument of a tail
  call is not borrowed; the callee gets ownership). 2026-10-14, master e4517c8, 12,705 definitions of
  idris2-lsp: 16.2% of the Boxed arguments can be borrowed (5,490 of 33,692). What blocks the rest: stored
  9,677, passed to an owning position 8,450, argument of a tail call that is not a loop 6,638, reused 1,252,
  `apply`/FFI 994, argument changed by the loop 613, returned 578, several reasons 5,433.
- **The effect.** Callee `drop`s removed 11,261 (530 in loops), callee `dup`s removed 510 (81), caller `dup`s
  removed 3,457 (1,042); against that, caller `drop`s added 7,081 (1,806, of which 2,906 are tail calls that
  stop being tail calls). The static net reduction is 8,147, 3.2% of all 251,732 `dup`/`drop`s. The weight
  inside loops is -153 (more is added than removed, so it can be a loss at run time). Definitions that need a
  wrapper with the owning convention (those referenced indirectly): 1,430. `dup`s of `case` fields (not counted
  as a net reduction under borrowing): 4,089 (1,859 in loops).
- **The trend.** The net reduction was 9,321 on 10-07 (3.2% of 284,067), 9,031 on 10-08 (3.5% of 256,350) and
  8,147 on 10-14 (3.2% of 251,732). Borrowing is not getting more effective; the change in the ratio comes from
  the denominator (PushDown, unboxing and FunDedup removed definitions and `dup`/`drop`s).
- **Decision:** not adopted in its current form. To revisit, start with two points: definitions that are only a
  `callRep` wrapper are excluded by "tail call that is not a loop", which may be too strict because at run time
  they are not trampolined; and whether the `dup` of a `case` field can be handled by borrowing (it can collide
  with reuse).
- **If the exclusion of tail-call arguments is lifted** (`--borrow-tail-stats`, idris2-lsp of 2026-10-08, the
  numbers as of then): keeping only candidates whose callee can borrow, the net reduction grows by +1,900 to
  +2,600 (0.7-1.0% of all), and the weight in loops goes from -214 to between -34 and -38, still negative. About
  70% of the gain is the tail-call `drop`s that are already counted and would disappear; only 27 credits fall
  inside loops. Most of the 13,905 excluded arguments (10,093 sites whose callee is an owning position) move
  only if borrow inference is widened to other arguments (fewer owning positions).

## Direct tail calls lifted (2026-11-13)

`rcexpr-lint --borrow-stats-direct` counts a tail call that is a direct call (`callRep`, what `LeafTail` and
`DualABI` make) as an ordinary call: its callee is not reached through a closure, and is outside any cycle of
tail calls, so the caller can drop what it passed after the call without the stack growing without bound. A tail
call made through a closure (`call`) must stay excluded, because the closure runs after the caller's `drop`.
idris2-lsp on master 4a74924, 246,595 `dup`/`drop`s, final IR:

| | rule as it was | direct tail calls lifted |
|---|---|---|
| borrowable parameters | 5,896 (19.2%) | 7,470 (24.3%) |
| blocked only by "non-loop tail call" | 5,931 | 66 |
| callee `drop`s removed | 11,785 | 13,608 |
| caller `drop`s added | 7,409 | 6,953 |
| net reduction | 8,534 (3.4%) | 11,579 (4.6%) |
| net reduction in loops | +142 | +1,113 |

The weight in loops turns positive, which was the worry of the 10-14 numbers. But `dup`/`drop` are about 19% of
the instructions (`teardown` apart), so 4.6% of them is about 0.9% of the instructions, 1-2% at the most with the
weight of loops. Wall time has followed the instruction count at less than half the rate in the changes of
2026-11 (the inline guard of the trampoline: -4.5% instructions, -1.7% time). Against that, borrowing needs a pass
that fixes the convention of every parameter over the call graph, an owned-convention wrapper for each of the 1,584
definitions referenced indirectly, a place in the pipeline after `annotate` (the facts that decide it come from
`Reuse`, `Loop` and `DualABI`), and a way for the 5,224 `dup`s of case fields, which collide with reuse. Still not
adopted.

## Counted again, on rc2's own IR too (2026-12-02)

`rcexpr-lint --borrow-stats-direct` on the final IR of master at 6cab7797 (after #396), rc2-norepl (12,510
definitions) and idris2-lsp (11,304). The last column is the table above (2026-11-13).

| | rc2-norepl | idris2-lsp | idris2-lsp, 11-13 |
|---|---|---|---|
| `dup`/`drop`s in all | 214,764 | 181,300 | 246,595 |
| borrowable parameters | 8,198 (23.5%) | 6,665 (22.2%) | 7,470 (24.3%) |
| callee `drop`s removed | 13,881 | 11,272 | 13,608 |
| caller `drop`s added | 6,759 | 5,538 | 6,953 |
| net reduction | 12,757 (5.9%) | 9,930 (5.4%) | 11,579 (4.6%) |
| net reduction in loops | +1,955 | +1,142 | +1,113 |
| definitions needing an owned wrapper | 1,623 | 1,480 | 1,584 |
| `dup`s of case fields, not counted | 5,884 | not recorded | 5,224 |

With the rule as it was (a direct tail call is not an ordinary call): 9,696 (4.5%) on rc2-norepl, 7,886 (4.3%)
on idris2-lsp. On rc2-norepl what blocks the rest is mostly a parameter passed to an owning position (13,832) and
one stored in a constructor or closure (8,850).

The number of `dup`/`drop`s fell by a quarter on idris2-lsp since 11-13 (`PushDown`, `DupMerge`, the NULL-typed
parameters), and the share that borrowing could remove grew a little (4.6% to 5.4%). Taking `dup`/`drop` as
about 19% of the instructions (measured before those changes, so now probably less), that is about 1.1% of the
instructions on rc2-norepl and 1.0% on idris2-lsp (0.9% on 11-13), and wall time follows at less than half that
rate, around 0.5%. The cost is the one listed above. Still not adopted. The tables are in
`tmp/borrow/` (not in the repository).

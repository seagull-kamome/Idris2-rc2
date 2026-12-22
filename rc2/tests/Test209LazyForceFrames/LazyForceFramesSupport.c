// Copyright 2026, HATTORI Hiroki and contributors. All rights reserved.
// Licensed under the BSD 3-Clause License.

// Spliced into the generated C by Test209LazyForceFrames.idr's `%cg rc2
// extraRuntime`, after `#include <idris2rc2_runtime.h>`. Not named
// Test209LazyForceFrames.c: verify.sh would also link it in as a companion
// object, a second definition of each function.

#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>

static IDRIS2RC2_Value **idris2rc2_test209_cells;
static int64_t idris2rc2_test209_len;
static int64_t idris2rc2_test209_entered;
static int idris2rc2_test209_cyclic;

// Cell i forces cell i + 1; the last one returns the chain's length, or
// forces the first one when the chain is a cycle. Cells are entered in
// order, so the count of entries so far is this cell's index.
static IDRIS2RC2_Value *idris2rc2_test209_step(void) {
  int64_t i = idris2rc2_test209_entered++;
  if (i + 1 < idris2rc2_test209_len)
    return idris2rc2_force(idris2rc2_test209_cells[i + 1]);
  if (idris2rc2_test209_cyclic)
    return idris2rc2_force(idris2rc2_test209_cells[0]);
  return IDRIS2RC2_IMM_INT64(idris2rc2_test209_len);
}

static void idris2rc2_test209_build(int64_t len, int cyclic) {
  idris2rc2_test209_cells = malloc((size_t)len * sizeof *idris2rc2_test209_cells);
  for (int64_t i = 0; i < len; ++i)
    idris2rc2_test209_cells[i] =
        idris2rc2_mkLazy((IDRIS2RC2_Value *)idris2rc2_mkClosure(idris2rc2_test209_step, 0, 0));
  idris2rc2_test209_len = len;
  idris2rc2_test209_entered = 0;
  idris2rc2_test209_cyclic = cyclic;
}

// Forces a chain of `len` nested cells twice and returns the value, or -1
// when the second force entered a thunk again.
int64_t idris2rc2_test209_chain(int64_t len) {
  idris2rc2_test209_build(len, 0);
  IDRIS2RC2_Value *first = idris2rc2_force(idris2rc2_test209_cells[0]);
  int64_t entered = idris2rc2_test209_entered;
  IDRIS2RC2_Value *again = idris2rc2_force(idris2rc2_test209_cells[0]);
  int64_t result = entered == len && idris2rc2_test209_entered == len && first == again
                       ? idris2rc2_imm_signed(first)
                       : -1;
  idris2rc2_drop(first);
  idris2rc2_drop(again);
  for (int64_t i = 0; i < len; ++i)
    idris2rc2_drop(idris2rc2_test209_cells[i]);
  free(idris2rc2_test209_cells);
  return result;
}

// Forces a cycle of `len` cells: the runtime stops the program.
int64_t idris2rc2_test209_cycle(int64_t len) {
  fflush(stdout);
  idris2rc2_test209_build(len, 1);
  idris2rc2_drop(idris2rc2_force(idris2rc2_test209_cells[0]));
  return -1;
}

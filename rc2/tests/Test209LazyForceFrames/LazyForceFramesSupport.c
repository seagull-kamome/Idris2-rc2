// Copyright 2026, HATTORI Hiroki and contributors. All rights reserved.
// Licensed under the BSD 3-Clause License.

// Spliced into the generated C by Test209LazyForceFrames.idr's `%cg rc2
// extraRuntime`, after `#include <idris2rc2_runtime.h>`. Not named
// Test209LazyForceFrames.c: verify.sh would also link it in as a companion
// object, a second definition of each function.

#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <sys/wait.h>
#include <unistd.h>

static IDRIS2RC2_Value **idris2rc2_test209_cells;
static int64_t idris2rc2_test209_len;
static int64_t idris2rc2_test209_entered;
static int64_t idris2rc2_test209_back; // the cell the last one forces, or -1
static int idris2rc2_test209_fresh;    // reach each cell through a new one

static IDRIS2RC2_Value *idris2rc2_test209_through(IDRIS2RC2_Value *cell) {
  IDRIS2RC2_Value *r = idris2rc2_force(cell);
  idris2rc2_drop(cell);
  return r;
}

// Cell i forces cell i + 1; the last one returns the chain's length, or
// forces an earlier one (or itself) when the chain ends in a cycle. Cells are
// entered in order, so the count of entries so far is this cell's index, and
// entering more than there are means a cell was entered inside itself.
static IDRIS2RC2_Value *idris2rc2_test209_step(void) {
  int64_t next = ++idris2rc2_test209_entered;
  if (next > idris2rc2_test209_len) _exit(3);
  if (next == idris2rc2_test209_len) {
    if (idris2rc2_test209_back < 0) return IDRIS2RC2_IMM_INT64(idris2rc2_test209_len);
    next = idris2rc2_test209_back;
  }
  IDRIS2RC2_Value *cell = idris2rc2_test209_cells[next];
  if (!idris2rc2_test209_fresh) return idris2rc2_force(cell);
  IDRIS2RC2_Closure *k = idris2rc2_mkClosure((void *)idris2rc2_test209_through, 1, 1);
  k->args[0] = idris2rc2_dup(cell);
  IDRIS2RC2_Value *new = idris2rc2_mkLazy((IDRIS2RC2_Value *)k);
  IDRIS2RC2_Value *r = idris2rc2_force(new);
  idris2rc2_drop(new);
  return r;
}

static void idris2rc2_test209_build(int64_t len, int64_t back, int fresh) {
  idris2rc2_test209_cells = malloc((size_t)len * sizeof *idris2rc2_test209_cells);
  for (int64_t i = 0; i < len; ++i)
    idris2rc2_test209_cells[i] =
        idris2rc2_mkLazy((IDRIS2RC2_Value *)idris2rc2_mkClosure(idris2rc2_test209_step, 0, 0));
  idris2rc2_test209_len = len;
  idris2rc2_test209_entered = 0;
  idris2rc2_test209_back = back;
  idris2rc2_test209_fresh = fresh;
}

// Forces a chain of `len` nested cells twice and returns the value, or -1
// when the second force entered a thunk again.
int64_t idris2rc2_test209_chain(int64_t len) {
  idris2rc2_test209_build(len, -1, 0);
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

// Forces `before` cells that lead into a cycle of `around` cells: the
// runtime stops the program.
int64_t idris2rc2_test209_cycle(int64_t before, int64_t around, int64_t fresh) {
  fflush(stdout);
  idris2rc2_test209_build(before + around, before, fresh != 0);
  idris2rc2_drop(idris2rc2_force(idris2rc2_test209_cells[0]));
  return -1;
}

// The same in a child process, without the message: its exit status.
int64_t idris2rc2_test209_cycleStatus(int64_t before, int64_t around, int64_t fresh) {
  fflush(stdout);
  pid_t child = fork();
  if (child == 0) {
    if (!freopen("/dev/null", "w", stderr)) _exit(4);
    idris2rc2_test209_cycle(before, around, fresh);
    _exit(5);
  }
  int status;
  if (child < 0 || waitpid(child, &status, 0) != child || !WIFEXITED(status)) return -1;
  return WEXITSTATUS(status);
}

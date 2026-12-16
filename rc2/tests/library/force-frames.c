// A C host shares the current lazy evaluation with the rc2 runtime.
#include "idris2rc2_force_frame.h"
#include "idris2rc2_runtime.h"

#include <stdio.h>
#include <stdlib.h>

static IDRIS2RC2_Value *idris2rc2_test_root;

static IDRIS2RC2_Value *idris2rc2_test_reentered(void) {
  fputs("evaluated an already active cell\n", stderr);
  exit(3);
}

static IDRIS2RC2_Value *idris2rc2_test_nested(void) {
  IDRIS2RC2_ForceFrame **head = idris2rc2_force_frames_v1();
  if (!*head || (*head)->cell != idris2rc2_test_root) {
    fputs("the host did not see the runtime's active cell\n", stderr);
    exit(2);
  }
  IDRIS2RC2_Closure *k = idris2rc2_mkClosure(idris2rc2_test_reentered, 0, 0);
  IDRIS2RC2_Value *cell = idris2rc2_mkLazy((IDRIS2RC2_Value *)k);
  IDRIS2RC2_ForceFrame active = {cell, *head};
  *head = &active;
  IDRIS2RC2_Value *result = idris2rc2_force(cell);
  *head = active.previous;
  idris2rc2_drop(cell);
  return result;
}

int main(void) {
  idris2rc2_rtInit();
  IDRIS2RC2_Closure *k = idris2rc2_mkClosure(idris2rc2_test_nested, 0, 0);
  idris2rc2_test_root = idris2rc2_mkLazy((IDRIS2RC2_Value *)k);
  idris2rc2_drop(idris2rc2_force(idris2rc2_test_root));
  idris2rc2_drop(idris2rc2_test_root);
  idris2rc2_rtFinish();
  return 4;
}

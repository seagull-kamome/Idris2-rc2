// A C host of the libraries: what they export, through the generated headers.
#include <gmp.h>
#include <stdio.h>
#include <stdlib.h>

#include "idris2rc2_runtime.h"
#include "addlib.h"
#include "add2lib.h"

int main(void) {
  idris2rc2_rtInit();
  printf("%ld %ld\n", (long)libadd_two(10, 32), (long)lib2_add_two(1, 2));
  char *g = libgreet("world");
  char *h = lib2_greet("world");
  printf("%s / %s\n", g, h);
  free(g);
  free(h);
  mpz_t a, b, r;
  mpz_init_set_ui(a, 12345678901UL);
  mpz_init_set_ui(b, 1000000UL);
  libtotal(r, a, b);
  gmp_printf("%Zd\n", r);
  mpz_clear(r);
  mpz_clear(a);
  mpz_clear(b);
  // IO () and Int32 -> Int32 -> IO (): `void` functions, arguments narrowed, the world not among them
  libbump();
  libbump();
  libadd_to(40, 2);
  libadd_to(-5, 2);
  printf("%ld\n", (long)libcount());
  lib2_bump();
  lib2_add_to(-5, 2);
  printf("%ld\n", (long)lib2_count());
  // The host and two memo cells each own one reference to the same box.
  static idris2rc2_memo_boxed cells[] = {IDRIS2RC2_MEMO_BOXED_INIT, IDRIS2RC2_MEMO_BOXED_INIT};
  IDRIS2RC2_Value *box = idris2rc2_mkInt64Boxed(42);
  unsigned initial = atomic_load(&box->header.refCount);
  for (int i = 0; i < 2; ++i) {
    if (!idris2rc2_memo_boxed_claim(&cells[i])) return 1;
    idris2rc2_memo_boxed_store(&cells[i], box);
  }
  unsigned stored = atomic_load(&box->header.refCount);
  idris2rc2_rtFinish();
  unsigned finished = atomic_load(&box->header.refCount);
  idris2rc2_drop(box);
  printf("boxed memo refs: %u -> %u -> %u\n", initial, stored, finished);
  return 0;
}

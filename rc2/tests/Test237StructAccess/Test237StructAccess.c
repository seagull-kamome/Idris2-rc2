// Copyright 2026, HATTORI Hiroki and contributors. All rights reserved.
// Licensed under the BSD 3-Clause License.

#include "Test237StructAccess.h"
#include <pthread.h>
#include <stdlib.h>
#include <unistd.h>

void *idris2rc2_test237_make(int64_t x) {
    struct test237_own *c = malloc(sizeof(*c));
    c->x = x;
    c->done = 0;
    return c;
}

static void *finish(void *p) {
    usleep(50000);
    __atomic_store_n(&((struct test237_own *)p)->done, 7, __ATOMIC_SEQ_CST);
    return NULL;
}

void idris2rc2_test237_finish(void *p) {
    pthread_t t;
    pthread_create(&t, NULL, finish, p);
    pthread_detach(t);
}

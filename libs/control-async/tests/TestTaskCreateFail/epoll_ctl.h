// Compiled into TestTaskCreateFail's generated C (-include, see ../verify.sh): an
// `epoll_ctl` whose n-th addition from now fails, as at fs.epoll.max_user_watches.

#pragma once

#include <errno.h>
#include <sys/epoll.h>

static int idris2rc2_test_epoll_add_fails_at; // 0: no addition fails

static inline int idris2rc2_test_epoll_ctl(int epfd, int op, int fd, struct epoll_event *event) {
  if (op == EPOLL_CTL_ADD && idris2rc2_test_epoll_add_fails_at > 0 && --idris2rc2_test_epoll_add_fails_at == 0) {
    errno = ENOSPC;
    return -1;
  }
  return epoll_ctl(epfd, op, fd, event);
}

#define epoll_ctl idris2rc2_test_epoll_ctl

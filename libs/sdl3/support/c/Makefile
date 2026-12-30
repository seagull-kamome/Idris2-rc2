# Needs the SDL3 headers (`pkg-config sdl3`) and a C compiler.

CC ?= cc
AR ?= ar

# Must match sdl3.ipkg's own `version` field.
SDL3_VERSION := 0.1.0
IDRIS2_LIBDIR := $(shell idris2 --libdir)
LIBDIR := $(IDRIS2_LIBDIR)/sdl3-$(SDL3_VERSION)/lib

CPPFLAGS += -I$(IDRIS2_LIBDIR)/support/rc2 -I$(IDRIS2_LIBDIR)/support/c $(shell pkg-config --cflags sdl3)

all: libidris2rc2_sdl3.a

idris2rc2_sdl3_util.o: idris2rc2_sdl3_util.c idris2rc2_sdl3_util.h
	$(CC) -fPIC -Wall -Wextra -Werror -O2 -std=gnu11 $(CPPFLAGS) -c $< -o $@

libidris2rc2_sdl3.a: idris2rc2_sdl3_util.o
	$(AR) rcs $@ $^

install: all
	mkdir -p $(LIBDIR)
	cp libidris2rc2_sdl3.a idris2rc2_sdl3_util.h $(LIBDIR)/

clean:
	rm -f libidris2rc2_sdl3.a idris2rc2_sdl3_util.o

.PHONY: all install clean

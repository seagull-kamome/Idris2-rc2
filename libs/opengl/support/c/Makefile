# Plain C: no GL header or library is needed, see ../../doc/opengl.md.

CC ?= cc
AR ?= ar

# Must match opengl.ipkg's own `version` field.
OPENGL_VERSION := 0.1.0
LIBDIR = $(shell idris2 --libdir)/opengl-$(OPENGL_VERSION)/lib

HEADERS := idris2rc2_opengl_gl.h idris2rc2_opengl_functions.inc

all: libidris2rc2_opengl.a

idris2rc2_opengl_gl.o: idris2rc2_opengl_gl.c $(HEADERS)
	$(CC) -fPIC -Wall -Wextra -Werror -O2 -std=c11 -ffunction-sections -fdata-sections -c $< -o $@

libidris2rc2_opengl.a: idris2rc2_opengl_gl.o
	$(AR) rcs $@ $^

install: all
	mkdir -p $(LIBDIR)
	cp libidris2rc2_opengl.a $(HEADERS) $(LIBDIR)/

clean:
	rm -f libidris2rc2_opengl.a idris2rc2_opengl_gl.o

.PHONY: all install clean

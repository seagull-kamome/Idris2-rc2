CC ?= cc
AR ?= ar

# Must match stb-image.ipkg's own `version` field.
STB_IMAGE_VERSION := 0.1.0
LIBDIR = $(shell idris2 --libdir)/stb-image-$(STB_IMAGE_VERSION)/lib

all: libidris2rc2_stb_image.a

# -isystem: the warnings of stb's own code are not ours.
idris2rc2_stb_image_util.o: idris2rc2_stb_image_util.c idris2rc2_stb_image_util.h stb/stb_image.h stb/stb_image_write.h
	$(CC) -fPIC -Wall -Wextra -Werror -O2 -std=gnu11 $(CPPFLAGS) -isystem stb -c $< -o $@

libidris2rc2_stb_image.a: idris2rc2_stb_image_util.o
	$(AR) rcs $@ $^

install: all
	mkdir -p $(LIBDIR)
	cp libidris2rc2_stb_image.a idris2rc2_stb_image_util.h $(LIBDIR)/

clean:
	rm -f libidris2rc2_stb_image.a idris2rc2_stb_image_util.o

.PHONY: all install clean

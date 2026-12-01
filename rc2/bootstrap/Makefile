# Builds idris2-rc2-norepl, rc2's compiler built by rc2 itself, from the C in
# src/ (rc2's own output for rc2-norepl.ipkg, cut into parts by
# tools/c-split). It needs no Idris compiler and no Chez: a C compiler,
# ld, objcopy, nm, awk, GMP, and the two C libraries below, which it builds
# from their sources. See README.md; ./update.sh makes src/ again.
#
#   make -j4            build/exec/idris2-rc2-norepl
#   make clean          everything under build/ (and nothing in src/)

REPO    ?= $(abspath ../..)
RUNTIME ?= $(REPO)/rc2/support/rc2
SUPPORT ?= $(REPO)/idris2-src/support/c

# rc2 compiles with clang (Compiler.RC2.CC); `cc` is only make's default.
ifeq ($(origin CC),default)
CC = clang
endif
# The runtime's make must use the same compiler: the batched refcount calls
# take a different convention under clang (rc2/doc/batched-drops.md).
export CC
CFLAGS ?= -O2
# The prefix the compiler uses when IDRIS2_PREFIX is not set (upstream's
# IdrisPaths.yprefix; update.sh keeps it out of src/).
PREFIX ?= $(REPO)/install

NAME  = idris2-rc2-norepl
SRC   = src
BUILD = build
OBJ   = $(BUILD)/obj
EXE   = $(BUILD)/exec/$(NAME)

PARTS := $(sort $(wildcard $(SRC)/$(NAME)-*.c))
OBJS  := $(patsubst $(SRC)/%.c,$(OBJ)/%.o,$(PARTS))

# The flags rc2 itself compiles and links with (its .cmd file), with the
# paths of install/ replaced by the sources' own directories.
PART_FLAGS = -Werror -Wno-error=deprecated-declarations -ffunction-sections -fdata-sections \
             -I$(RUNTIME) -I$(SUPPORT) -DIDRIS2RC2_BOOT_PREFIX='"$(PREFIX)"'
LIBS = -lc -L$(RUNTIME) -lidris2rc2 $(SUPPORT)/libidris2_support.a -lgmp -lm -lpthread

.PHONY: all clean libs FORCE
all: $(EXE)

$(EXE): $(OBJ)/$(NAME).o $(RUNTIME)/libidris2rc2.a $(SUPPORT)/libidris2_support.a
	@mkdir -p $(@D)
	$(CC) -Wl,--gc-sections $< -o $@ $(LIBS)

# The parts' objects become the one object the whole C file would have made
# (tools/c-split/README.md, "The Makefile"): merged, what was `static` made
# local again, and what is not reached from a global symbol dropped.
$(OBJ)/$(NAME).o: $(OBJS)
	ld -r -o $(OBJ)/merged.o $^
	objcopy --localize-hidden $(OBJ)/merged.o
	nm -g --defined-only $(OBJ)/merged.o > $(OBJ)/syms.txt
	awk '{ print "-u", $$3 }' $(OBJ)/syms.txt > $(OBJ)/roots.txt
	ld -r --gc-sections @$(OBJ)/roots.txt -o $@ $(OBJ)/merged.o

$(OBJ)/%.o: $(SRC)/%.c $(SRC)/$(NAME).h | $(RUNTIME)/libidris2rc2.a $(SUPPORT)/libidris2_support.a
	@mkdir -p $(@D)
	$(CC) $(CFLAGS) $(PART_FLAGS) -c $< -o $@

# make sees files, not flags: the part that holds the prefix depends on a
# file that changes only when PREFIX does.
PREFIX_OBJS := $(patsubst $(SRC)/%.c,$(OBJ)/%.o,$(shell grep -l IDRIS2RC2_BOOT_PREFIX $(PARTS)))
$(PREFIX_OBJS): $(OBJ)/prefix
$(OBJ)/prefix: FORCE
	@mkdir -p $(@D)
	@echo '$(PREFIX)' | cmp -s - $@ || echo '$(PREFIX)' > $@
FORCE:

$(RUNTIME)/libidris2rc2.a:
	$(MAKE) -C $(RUNTIME) libidris2rc2.a

$(SUPPORT)/libidris2_support.a:
	$(MAKE) -C $(SUPPORT) libidris2_support.a

libs: $(RUNTIME)/libidris2rc2.a $(SUPPORT)/libidris2_support.a

clean:
	rm -rf $(BUILD)

# rc2/bootstrap

The C of `idris2-rc2-norepl`, rc2's compiler built by rc2 itself, and a
Makefile that builds it without any Idris compiler or Chez. It is the seed of
`rc2/doc/self-hosting.md` ("The seed", way 1): with it, a machine that has a C
compiler can build rc2 and then everything else.

```
src/idris2-rc2-norepl.h        the declarations of the whole program
src/idris2-rc2-norepl-K.c      the parts (rc2's output, cut by tools/c-split)
Makefile                       builds build/exec/idris2-rc2-norepl
update.sh                      makes src/ again from the current sources
```

## Build

It needs a C compiler (`clang` unless `CC` says otherwise), `ld`, `objcopy`,
`nm`, `awk` and GMP. It builds the two C libraries the compiler links from
their sources: the rc2 runtime (`rc2/support/rc2`) and upstream's support
library (`idris2-src/support/c`).

```sh
make -C rc2/bootstrap -j4      # build/exec/idris2-rc2-norepl
```

`RUNTIME` and `SUPPORT` name other directories for the two libraries, and
`CFLAGS` replaces `-O2`.

## Use

The compiler's default prefix (`idris2 --prefix`; upstream's
`IdrisPaths.yprefix`) is set when it is built: `PREFIX`, by default the
`install/` of the checkout it is built in. `IDRIS2_PREFIX` overrides it at
run time, as for upstream's idris2.

```sh
make -C rc2/bootstrap -j4 PREFIX=/path/to/prefix
rc2/bootstrap/build/exec/idris2-rc2-norepl --install idris2-src/libs/prelude/prelude.ipkg
```

`src/` holds no path of the machine it was generated on: `update.sh` replaces
the prefix that machine had (read from `idris2-src/src/IdrisPaths.idr` when it
runs) by the macro `IDRIS2RC2_BOOT_PREFIX`, which the Makefile defines, and
stops if the prefix is still in the C in any other form.

## Make src/ again, and check it

```sh
rc2/bootstrap/update.sh           # src/ from the current sources
rc2/bootstrap/update.sh --check   # the compiler built from src/ gives src/ back
```

`update.sh` has the Chez-built `rc2/build/exec/idris2-rc2` write the C of
`rc2-norepl.ipkg` without compiling it (`--directive nocc`), replaces the
default prefix by `IDRIS2RC2_BOOT_PREFIX`, and has `tools/c-split` cut it.
The Makefile is not c-split's own (`--commands`): that one holds the absolute
paths of the machine it ran on.

`--check` is the fixed point of `rc2/doc/self-hosting.md`: the compiler made
by `make` writes the C of `rc2-norepl.ipkg` the same way, and the result must
equal `src/` byte for byte.

## Size in git

c-split cuts the C with `--renumber-locals --stable-names --drop-comments`
(`tools/c-split/README.md`, "Stable text"): the names rc2 and the Idris
frontend number across the whole program get names that only change when what
they name does, and the comments, mostly source positions, go. In git the
first version takes 7.6 MB; a week of rc2 changes adds 2.2 MB (10.1 MB
without the three options), and a change that only moves source lines adds
nothing.

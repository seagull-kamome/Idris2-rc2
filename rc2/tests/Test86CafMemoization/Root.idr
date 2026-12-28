module Root

%foreign "C:abs,libc 6,stdlib.h"
magnitude : Int32 -> Int32

export %noinline
answer : Int32
answer = magnitude (prim__cast_IntInt32 42)

export %noinline
plus : Int32 -> Int32
plus n = prim__add_Int32 answer n

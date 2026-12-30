||| C's `float` as an element of a `CArray`. Idris has only `Double`, while
||| vertices and matrices are handed to OpenGL as 32-bit floats.
|||
||| Copyright 2026, HATTORI Hiroki and contributors. All rights reserved.
||| Licensed under the BSD 3-Clause License.
module Graphics.GL.Float32

import System.FFI
import System.FFI.C.Ptr
import System.FFI.C.Sizeof

%default total

||| A number that is stored as a 32-bit float. In Idris code it stays a
||| `Double`; it is rounded when it is written to memory.
public export
record Float32 where
  constructor MkFloat32
  value : Double

public export %inline
Cast Double Float32 where cast = MkFloat32

public export %inline
Cast Float32 Double where cast = value

public export %inline
FromDouble Float32 where fromDouble = MkFloat32

public export %inline
Sizeof Float32 where sizeof_ = 4

%foreign "CExpr:(((float *)$1)[$2]),libc,stdint.h"
prim__fetch : Ptr Float32 -> Int32 -> PrimIO Double
%foreign "CExpr:(((float *)$1)[$2] = $3),libc,stdint.h"
prim__store : Ptr Float32 -> Int32 -> Double -> PrimIO ()
%foreign "CExpr:(((float *)$1)[$2]),libc,stdint.h"
prim__fetchGC : GCPtr Float32 -> Int32 -> PrimIO Double
%foreign "CExpr:(((float *)$1)[$2] = $3),libc,stdint.h"
prim__storeGC : GCPtr Float32 -> Int32 -> Double -> PrimIO ()

export %inline
PtrCFFI Float32 where
  unsafePtrFetch p i = MkFloat32 <$> primIO (prim__fetch p i)
  unsafePtrStore p i x = primIO (prim__store p i x.value)
  unsafeGCPtrFetch p i = MkFloat32 <$> primIO (prim__fetchGC p i)
  unsafeGCPtrStore p i x = primIO (prim__storeGC p i x.value)

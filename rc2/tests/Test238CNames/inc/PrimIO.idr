module PrimIO

-- Copyright 2026, HATTORI Hiroki and contributors. All rights reserved.
-- Licensed under the BSD 3-Clause License.

import Builtin

public export
data IORes : Type -> Type where
  MkIORes : (result : a) -> (1 w : %World) -> IORes a

public export
PrimIO : Type -> Type
PrimIO a = (1 w : %World) -> IORes a

export
data IO : Type -> Type where
  MkIO : (1 act : PrimIO a) -> IO a

export
fromPrim : PrimIO a -> IO a
fromPrim act = MkIO act

export
io_pure : a -> IO a
io_pure x = MkIO (MkIORes x)

export
io_bind : IO a -> (a -> IO b) -> IO b
io_bind (MkIO act) k = MkIO (\1 w => step (act w))
  where
    run : (1 act : IO b) -> PrimIO b
    run (MkIO act) = act

    step : (1 r : IORes a) -> IORes b
    step (MkIORes x w) = run (k x) w

export
unsafePerformIO : IO a -> a
unsafePerformIO (MkIO act) = case act %MkWorld of MkIORes x w => x

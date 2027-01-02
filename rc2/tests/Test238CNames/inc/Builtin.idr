module Builtin

-- Copyright 2026, HATTORI Hiroki and contributors. All rights reserved.
-- Licensed under the BSD 3-Clause License.

-- What IncMain and its modules need of `Builtin` and `PrimIO`, built with `--inc rc2` along with them: an
-- incremental link takes every module's object, and the installed libraries may have none.

public export
data Unit = MkUnit

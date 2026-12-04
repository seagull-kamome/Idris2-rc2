module Test197DependentShapes.Common

-- The value type of the dependent shapes (as in Test184DependentParam): `Value (vt k)` is a Bool, a
-- Nat or a String by the key `k`.

public export
data VT = AFlag | ACount | AText

public export
Value : VT -> Type
Value AFlag = Bool
Value ACount = Nat
Value AText = String

public export
data Key = Enable | Size | Name

public export
vt : Key -> VT
vt Enable = AFlag
vt Size = ACount
vt Name = AText

public export
allKeys : List Key
allKeys = [Enable, Size, Name]

export
tally : Nat -> String
tally Z = "."
tally (S k) = "+" ++ tally k

-- Only the Bool branch reads its value with a primitive; the Nat branch passes it on to `tally`, the String
-- branch returns it.
export
encode : (t : VT) -> Value t -> String
encode AFlag b = if b then "1" else "0"
encode ACount n = tally n
encode AText s = s

export
dflt : (k : Key) -> Value (vt k)
dflt Enable = True
dflt Size = 3
dflt Name = "hello"

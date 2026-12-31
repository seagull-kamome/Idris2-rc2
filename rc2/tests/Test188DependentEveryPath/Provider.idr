module Provider

public export
data Key = Flag | Text

public export
data Bit = Off | On

public export
Value : Key -> Type
Value Flag = Bit
Value Text = String

fromString : String -> String
fromString s = s

-- The case on the bit only justifies a native read in the Flag arm.
export
encode : (key : Key) -> Value key -> String
encode Flag Off = "0"
encode Flag On = "1"
encode Text s = s

module Main

import Root

-- The host calls firstByte directly. Its only Idris caller is plusByte.
%export "C:first_byte"
%noinline
firstByte : Int
firstByte = unsafePerformIO (ord <$> getChar)

%export "C:plus_byte"
%noinline
plusByte : Int -> Int
plusByte n = firstByte + n

-- Here Root.answer is private to the library. It can move into via,
-- but via is itself exported, so it cannot take the memo into twice.
%export "C:via"
%noinline
via : Int32 -> Int32
via n = answer + n

%export "C:twice"
%noinline
twice : Int32 -> Int32
twice n = via n * 2

main : IO ()
main = pure ()

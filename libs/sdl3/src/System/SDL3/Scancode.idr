||| Positions on the keyboard, named after the key at that place on a US
||| layout (`SDL_Scancode`). Use them for controls that go by place, such as
||| W, A, S and D; use a key event's `key` for what the user's layout puts there.
|||
||| Copyright 2026, HATTORI Hiroki and contributors. All rights reserved.
||| Licensed under the BSD 3-Clause License.
module System.SDL3.Scancode

import public Data.So

%default total

||| Whether the number is an index into SDL's table of keys.
public export
isScancode : Int32 -> Bool
isScancode n = 0 <= n && n < 512

public export
record Scancode where
  constructor MkScancode
  code : Int32
  {auto 0 inTable : So (isScancode code)}

||| The scancode of this number, or 0, SDL's "unknown key".
export
toScancode : Int32 -> Scancode
toScancode n = case choose (isScancode n) of
  Left _ => MkScancode n
  Right _ => MkScancode 0

public export %inline
Eq Scancode where
  a == b = a.code == b.code

export
Show Scancode where
  show s = "MkScancode " ++ show s.code

-------------------------------------------------------------------------------
-- The common keys. The support library's build checks the numbers against
-- SDL_scancode.h.

namespace Scancode
  public export %inline
  keyA : Scancode
  keyA = MkScancode 4

  public export %inline
  keyB : Scancode
  keyB = MkScancode 5

  public export %inline
  keyC : Scancode
  keyC = MkScancode 6

  public export %inline
  keyD : Scancode
  keyD = MkScancode 7

  public export %inline
  keyE : Scancode
  keyE = MkScancode 8

  public export %inline
  keyF : Scancode
  keyF = MkScancode 9

  public export %inline
  keyG : Scancode
  keyG = MkScancode 10

  public export %inline
  keyH : Scancode
  keyH = MkScancode 11

  public export %inline
  keyI : Scancode
  keyI = MkScancode 12

  public export %inline
  keyJ : Scancode
  keyJ = MkScancode 13

  public export %inline
  keyK : Scancode
  keyK = MkScancode 14

  public export %inline
  keyL : Scancode
  keyL = MkScancode 15

  public export %inline
  keyM : Scancode
  keyM = MkScancode 16

  public export %inline
  keyN : Scancode
  keyN = MkScancode 17

  public export %inline
  keyO : Scancode
  keyO = MkScancode 18

  public export %inline
  keyP : Scancode
  keyP = MkScancode 19

  public export %inline
  keyQ : Scancode
  keyQ = MkScancode 20

  public export %inline
  keyR : Scancode
  keyR = MkScancode 21

  public export %inline
  keyS : Scancode
  keyS = MkScancode 22

  public export %inline
  keyT : Scancode
  keyT = MkScancode 23

  public export %inline
  keyU : Scancode
  keyU = MkScancode 24

  public export %inline
  keyV : Scancode
  keyV = MkScancode 25

  public export %inline
  keyW : Scancode
  keyW = MkScancode 26

  public export %inline
  keyX : Scancode
  keyX = MkScancode 27

  public export %inline
  keyY : Scancode
  keyY = MkScancode 28

  public export %inline
  keyZ : Scancode
  keyZ = MkScancode 29

  public export %inline
  digit1 : Scancode
  digit1 = MkScancode 30

  public export %inline
  digit2 : Scancode
  digit2 = MkScancode 31

  public export %inline
  digit3 : Scancode
  digit3 = MkScancode 32

  public export %inline
  digit4 : Scancode
  digit4 = MkScancode 33

  public export %inline
  digit5 : Scancode
  digit5 = MkScancode 34

  public export %inline
  digit6 : Scancode
  digit6 = MkScancode 35

  public export %inline
  digit7 : Scancode
  digit7 = MkScancode 36

  public export %inline
  digit8 : Scancode
  digit8 = MkScancode 37

  public export %inline
  digit9 : Scancode
  digit9 = MkScancode 38

  public export %inline
  digit0 : Scancode
  digit0 = MkScancode 39

  public export %inline
  return : Scancode
  return = MkScancode 40

  public export %inline
  escape : Scancode
  escape = MkScancode 41

  public export %inline
  backspace : Scancode
  backspace = MkScancode 42

  public export %inline
  tab : Scancode
  tab = MkScancode 43

  public export %inline
  space : Scancode
  space = MkScancode 44

  public export %inline
  minus : Scancode
  minus = MkScancode 45

  public export %inline
  equals : Scancode
  equals = MkScancode 46

  public export %inline
  leftBracket : Scancode
  leftBracket = MkScancode 47

  public export %inline
  rightBracket : Scancode
  rightBracket = MkScancode 48

  public export %inline
  backslash : Scancode
  backslash = MkScancode 49

  public export %inline
  semicolon : Scancode
  semicolon = MkScancode 51

  public export %inline
  apostrophe : Scancode
  apostrophe = MkScancode 52

  public export %inline
  grave : Scancode
  grave = MkScancode 53

  public export %inline
  comma : Scancode
  comma = MkScancode 54

  public export %inline
  period : Scancode
  period = MkScancode 55

  public export %inline
  slash : Scancode
  slash = MkScancode 56

  public export %inline
  capsLock : Scancode
  capsLock = MkScancode 57

  public export %inline
  f1 : Scancode
  f1 = MkScancode 58

  public export %inline
  f2 : Scancode
  f2 = MkScancode 59

  public export %inline
  f3 : Scancode
  f3 = MkScancode 60

  public export %inline
  f4 : Scancode
  f4 = MkScancode 61

  public export %inline
  f5 : Scancode
  f5 = MkScancode 62

  public export %inline
  f6 : Scancode
  f6 = MkScancode 63

  public export %inline
  f7 : Scancode
  f7 = MkScancode 64

  public export %inline
  f8 : Scancode
  f8 = MkScancode 65

  public export %inline
  f9 : Scancode
  f9 = MkScancode 66

  public export %inline
  f10 : Scancode
  f10 = MkScancode 67

  public export %inline
  f11 : Scancode
  f11 = MkScancode 68

  public export %inline
  f12 : Scancode
  f12 = MkScancode 69

  public export %inline
  insert : Scancode
  insert = MkScancode 73

  public export %inline
  home : Scancode
  home = MkScancode 74

  public export %inline
  pageUp : Scancode
  pageUp = MkScancode 75

  public export %inline
  delete : Scancode
  delete = MkScancode 76

  public export %inline
  end : Scancode
  end = MkScancode 77

  public export %inline
  pageDown : Scancode
  pageDown = MkScancode 78

  public export %inline
  right : Scancode
  right = MkScancode 79

  public export %inline
  left : Scancode
  left = MkScancode 80

  public export %inline
  down : Scancode
  down = MkScancode 81

  public export %inline
  up : Scancode
  up = MkScancode 82

  public export %inline
  leftCtrl : Scancode
  leftCtrl = MkScancode 224

  public export %inline
  leftShift : Scancode
  leftShift = MkScancode 225

  public export %inline
  leftAlt : Scancode
  leftAlt = MkScancode 226

  public export %inline
  leftGui : Scancode
  leftGui = MkScancode 227

  public export %inline
  rightCtrl : Scancode
  rightCtrl = MkScancode 228

  public export %inline
  rightShift : Scancode
  rightShift = MkScancode 229

  public export %inline
  rightAlt : Scancode
  rightAlt = MkScancode 230

  public export %inline
  rightGui : Scancode
  rightGui = MkScancode 231

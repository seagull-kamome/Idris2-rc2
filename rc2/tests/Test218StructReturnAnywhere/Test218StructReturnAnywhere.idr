module Main

-- A struct-eligible callee: every result is a one-field constructor,
-- Left String or Right Int (doc/struct-return.md).
step : Int -> Int -> Either String Int
step 0 x = if x < 0 then Left (show x) else Right x
step d x = case step (d - 1) (x + 1) of
             Left e => Left e
             Right v => Right (v + 1)

-- (1) The case is inside a branch of the body, not the next expression
-- after the call: the call's result is still only taken apart.
inBranch : Int -> Int -> Int -> Int
inBranch n m acc =
  if m > 0
    then case step n m of
           Left _ => acc
           Right v => v + acc
    else case step n (m + 2) of
           Left e => acc + cast {to = Int} (length e)
           Right v => acc + v

-- (2) A case on the result in one let, and a drop of the cell whose
-- constructor is not known after it: the drop becomes a case that drops
-- the fields.
caseAndDrop : Int -> Int -> Int -> Int
caseAndDrop n m acc =
  let r = step n m
      k = case r of
            Right v => v + acc
            Left _ => acc
  in k + 1

-- (3) Two cases on the same result, in two branches.
twoCases : Int -> Int -> Int -> Int
twoCases n m acc =
  let r = step n m
  in if n > m
       then case r of
              Right v => v + acc
              Left _ => acc
       else case r of
              Right v => v * 2 + acc
              Left _ => acc + 1

-- (4) The result is stored, not taken apart: this site stays boxed.
keepStored : Int -> Int -> List (Either String Int) -> List (Either String Int)
keepStored n m acc = step n m :: acc

sumEither : List (Either String Int) -> Int
sumEither [] = 0
sumEither (Left _ :: xs) = sumEither xs
sumEither (Right v :: xs) = v + sumEither xs

main : IO ()
main = do
  printLn (inBranch 2 3 0)
  printLn (inBranch 5 (-1) 10)
  printLn (caseAndDrop 4 2 100)
  printLn (caseAndDrop 1 7 100)
  printLn (twoCases 3 1 0)
  printLn (twoCases 0 9 5)
  printLn (sumEither (keepStored 0 4 (keepStored 3 0 (keepStored 1 1 []))))
  printLn (sumEither (keepStored 2 2 [Left "x", Right 7]))
  -- An allocated Left payload is read once or dropped on the two paths.
  printLn (inBranch 2 (-18) 3)
  printLn (caseAndDrop 2 (-9) 12)
  printLn (twoCases 1 (-8) 12)

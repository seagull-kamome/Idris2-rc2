module Provider

public export
data Chain = End | Link Int Chain

export %noinline
transform : (Int -> Int) -> Chain -> Chain
transform f End = End
transform f (Link x xs) = Link (f x) (transform f xs)

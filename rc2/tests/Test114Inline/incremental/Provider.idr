module Provider

%noinline
export
first : Int -> Int
first x = prim__add_Int x 3

%noinline
export
second : Int -> Int
second x = prim__add_Int x 3

%noinline
export
other : Int -> Int
other x = prim__add_Int x 4

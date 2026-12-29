module Client

import Provider

export
readAll : Int -> Int
readAll x = prim__add_Int (first x) (prim__add_Int (second x) (other x))

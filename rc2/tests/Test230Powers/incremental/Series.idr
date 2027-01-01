module Series
import Provider

export %noinline
series : Int -> Chain
series 0 = End
series n = Link 0 (transform (\x => prim__add_Int x 1) (series (prim__sub_Int n 1)))

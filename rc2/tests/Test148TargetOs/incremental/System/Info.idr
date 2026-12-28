module System.Info

%extern prim__os : String
%extern prim__codegen : String

export
platform : String
platform = prim__os

export
backend : String
backend = prim__codegen

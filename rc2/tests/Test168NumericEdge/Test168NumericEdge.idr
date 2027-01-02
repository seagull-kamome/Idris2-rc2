module Main

-- Copyright 2026, HATTORI Hiroki and contributors. All rights reserved.
-- Licensed under the BSD 3-Clause License.

-- Numeric edge cases checked against a saved output: Euclidean mod with negative operands, minBound div -1, non-finite Double to Integer, Double to Int wrap, the Double/Char Cast matrix, locale-independent Double<->String, integer show at the bounds, exact Double equality, subnormal Double literals, String to number and shifts by any count.
-- Each section is a formerly separate test kept verbatim as its own
-- module (its `main` renamed `run`); see rc2/tests/README.md.

import Test168NumericEdge.EuclidModNegative
import Test168NumericEdge.IntMinDivMinusOne
import Test168NumericEdge.DoubleNonFiniteToInteger
import Test168NumericEdge.DoubleToIntWrap
import Test168NumericEdge.CastMatrix
import Test168NumericEdge.DoubleString
import Test168NumericEdge.IntToString
import Test168NumericEdge.DoubleEq
import Test168NumericEdge.SubnormalLiteral
import Test168NumericEdge.StringToNumber
import Test168NumericEdge.ShiftCount

main : IO ()
main = do
    EuclidModNegative.run
    IntMinDivMinusOne.run
    DoubleNonFiniteToInteger.run
    DoubleToIntWrap.run
    CastMatrix.run
    DoubleString.run
    IntToString.run
    DoubleEq.run
    SubnormalLiteral.run
    StringToNumber.run
    ShiftCount.run

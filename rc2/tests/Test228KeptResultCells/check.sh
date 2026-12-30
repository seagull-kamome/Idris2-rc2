#!/usr/bin/env bash
# verify.sh calls this with the build directory and test name.
set -u
awk -v test="$2" '
  function check(ok, label) {
    print (ok ? "PASS  " : "FAIL  ") test " (" label ")"
  }
  /^def / { fn = $2 }
  / con .* reuse= / { reused[fn] = 1 }
  $1 == "call" { boxed[$2]++ }

  # A call inside the wrapper alone proves nothing about its clients.
  $1 == "callRep" && / -> Ret2:/ {
    name = $2
    sub(/^\{idris2rc2_worker_Main_/, "Main.", name)
    sub(/:.*/, "", name)
    if (fn != name) {
      unpack[name]++
      if (fn ~ /worker_Main_recur:/) inRecur[name] = NR
    }
  }
  $1 == "callRep" && $2 == fn && fn ~ /worker_Main_recur:/ { self = NR }

  END {
    check(reused["Main.move"] && boxed["Main.move"] == 3,
          "move reuses its cell for three boxed calls")
    check(reused["Main.shift"] && boxed["Main.shift"] == 2,
          "shift reuses its cell when only the exit unpacks")
    check(boxed["Main.mix"] == 1 && unpack["Main.mix"] == 1,
          "mix keeps its struct at an even split inside the loop")
    check(boxed["Main.turn"] == 3 && unpack["Main.turn"] == 1,
          "turn returns a struct in the loop after three boxed calls")
    check(boxed["Main.before"] == 3 && boxed["Main.after"] == 3 &&
          inRecur["Main.before"] && inRecur["Main.before"] < self &&
          self < inRecur["Main.after"],
          "recur unpacks structs before and after its self-call")
  }
' "$1/${2}_rc2.rcexpr"

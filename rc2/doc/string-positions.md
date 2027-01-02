# Character positions in a String

A `String` is UTF-8 bytes, and Idris counts characters. Finding character `i`
meant decoding every character before it, so a loop over positions took time
with the square of the length, and so did a loop over `strUncons`, which copied
the rest at every step. contrib's `Data.String.Parser` reads with `strIndex` at
a growing position: 100,000 kanji took 16.7 seconds.

Nothing in the IR changes. The runtime (`idris2rc2_strings.c`,
`idris2rc2_utf8.c`) keeps the bytes as they are, NUL-terminated for the FFI, and
remembers what it found out about them. The cell's layout is in
`constructor-layout.md`, "Strings".

## Counting sixteen bytes at a time

`idris2rc2_utf8Skip` goes from one character boundary to the one `n` characters
on. Every byte starts a character unless the character before it takes it in,
which the up to three bytes before it decide: a continuation byte is taken in
when the nearest byte before it that is not one is a lead byte of a long enough
sequence. `takenIn16` answers that for sixteen bytes with GCC's vector
extension, which clang has too and which needs no particular CPU.

Counting the bytes that are not continuation bytes is simpler and faster, but
gives another answer for malformed text: a stray continuation
byte is a character of its own (`decodeBounded`, as on Chez).

## Positions outside the String

`strSubstr` takes a negative start and a negative length as 0, and ends where
the String does. That is Chez's `string-substr`, and so the type checker's
answer, which a program may hold as a proof
(`strSubstr (-1) 3 "hello" = "hel"` by `Refl`).

## The mark: ASCII or not

In an all-ASCII String the position is the byte offset. `header.reserved` says
`ASCII`, `NONASCII`, or neither: nobody has looked yet.

- A literal is marked by the compiler (`IDRIS2RC2_STOCKSTR`), because it is in
  read-only memory.
- `++`, `strCons`, `pack`, `concat`, `strSubstr` and `strTail` pass on what they
  know.
- Otherwise `strLength` looks, and so does a lookup, but only once the position
  is past a sixteenth of the length: before that, a scan of the whole String
  could cost more than the lookup did.

The mark is set with an atomic OR once the program has threads. It says
something about bytes that never change, so it does not matter who sets it.
An immortal String is not marked at run time.

## The cursor and the table

A String of 1,024 bytes or more has an `IDRIS2RC2_StringAux` (24 bytes) between
its cell and its bytes. It is used when the String is not ASCII.

- **`cursor`**: the last position looked up and its byte offset, in one word. The
  next lookup starts there, forwards or backwards. A reader that goes from the
  front pays for each character once.
- **`table`**: the byte offset of every 128th character. It serves lookups that
  are far from the cursor: two readers of one String, or jumps.
- **`work`**: how much the lookups have scanned. The table is built when that
  comes to two passes over the String.
- **`chars`**: the number of characters, once `strLength` has counted them.

The cursor is only a hint. A reader keeps its own position, an `Int`, and any
number of them can read one String: one overwriting another's cursor costs time
and never changes an answer.

The table costs two to three passes to build, so building it at the first lookup
would lose for a String that is read a few times. Waiting until the scans have
cost as much bounds the loss whatever the program does. For 100,000 kanji and
lookups at random positions, in microseconds, building included:

| lookups | 1 | 5 | 10 | 30 | 100 | 1,000 |
|---|---|---|---|---|---|---|
| decoding from the start (before) | 3 | 343 | 768 | 2,793 | 10,820 | 118,210 |
| counting sixteen at a time only | 0.8 | 59 | 129 | 501 | 1,828 | 20,105 |
| cursor and table | 0.8 | 47 | 88 | 177 | 184 | 293 |

Threads may race. The cursor is one atomic word, and the other fields are right
whatever the others say. Two threads that build the table at once both finish
it, and the one that is late to publish it frees its own.

## Dropping the front

`strTail`, and `strSubstr` when it reaches the end, do not copy the rest of a
long String.

- **Unshared**: `str` moves forward in place. A loop over `strUncons` stays in
  one cell.
- **Shared**: the result is a slice, a cell with the `SLICE` bit whose `str`
  points into the other String and which keeps that one alive (its parent, the
  word after the cell and its aux part). The end of a String ends with the same
  NUL, so a slice needs no copy to cross the FFI, and that is why only an end is
  ever shared. A slice of a slice has the first one's parent.

`withIteratorString` (`Data.String.Iterator`) gives the rest as a slice too. The
iterator itself has nothing to gain here: it holds a byte offset.

The rest is copied instead when

- it is shorter than 64 bytes,
- it is less than half of the String it would keep alive, so that no more bytes
  are held for nothing than are in use, or
- the parent has 32,768 references: a count that reaches 65,535 stays there, and
  the parent would never be freed. The copy is the parent of the slices after it.

`strAppend` extends neither a slice nor a String whose front was dropped in
place.

## Results (2026-12-28)

x86-64, 4 cores, gcc 13. Time to read the whole input once.

| | characters | ASCII before | after | kanji before | after |
|---|---|---|---|---|---|
| `Data.String.Parser` | about 60 | 16.4 µs | 14.3 µs | 23.6 µs | 20.7 µs |
| | 1,000 | 0.67 ms | 0.25 ms | 1.99 ms | 0.29 ms |
| | 10,000 | 40.9 ms | 2.5 ms | 158 ms | 2.8 ms |
| | 100,000 | 3.96 s | 24.6 ms | 16.7 s | 27.7 ms |
| `strUncons` to the end | 100,000 | 107 ms | 0.69 ms | 219 ms | 1.0 ms |
| `strIndex` from the front | 100,000 | 5.5 s | 0.51 ms | 13.5 s | 1.4 ms |
| `strIndex` from both ends | 100,000 | 5.1 s | 0.53 ms | 13.8 s | 8.1 ms |
| a line at a time with an iterator | 100,000 | 2.7 ms | 0.63 ms | 8.2 ms | 0.80 ms |

Strings of 1 to 24 characters: `++`, `strIndex`, `strUncons`, `strSubstr`, `pack`
and comparison are 5% to 50% faster, and `words`, which is `unpack` and `pack`,
is about 1% slower.

rc2 compiled by itself runs 0.13% more instructions to type-check the prelude, for
the marks that `++` passes on; its executable has 5,008 bytes more code.

## Limits

- A long literal that is not ASCII has nowhere to keep a cursor, so every lookup
  counts from the start.
- A thread that reads far from the others takes the cursor from them until the
  table is there.

## Tests

`rc2/tests/strings/run.sh` compares random operations with a plain array of bytes
decoded from the start, malformed UTF-8 included; checks that the ends of a
String can outnumber its reference count, that two readers scan a bounded number
of bytes a lookup, and that threads can share Strings. `Test215StringPositions`
runs contrib's parser and iterator, and its expected output is what Chez prints;
then it passes Strings of every layout to C, which must read the same bytes.

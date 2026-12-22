||| The type of a TCP or UDP port number, apart from `System.Posix.Socket` so
||| that `Network.Address` can re-export it alone.
module System.Posix.Socket.Port

-- Copyright 2026, HATTORI Hiroki and contributors. All rights reserved.
-- Licensed under the BSD 3-Clause License.

%default total

||| A port number, 0 to 65535: 16 bits, as in `struct sockaddr_in`.
public export
Port : Type
Port = Bits16

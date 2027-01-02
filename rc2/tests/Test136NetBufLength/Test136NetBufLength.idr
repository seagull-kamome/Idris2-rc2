module Main

-- Copyright 2026, HATTORI Hiroki and contributors. All rights reserved.
-- Licensed under the BSD 3-Clause License.

-- `sendBuf` and `recvBuf` (idrnet_send_buf / idrnet_recv_buf in
-- rc2/support/rc2/idris_net.c) put the bytes through `htonl` / `ntohl` a word at a
-- time. The conversion must stay inside the `len` bytes: for every length from 1
-- to 9, the bytes that were sent are the bytes that arrive, and valgrind (this test
-- is in LEAK_SENSITIVE_TESTS) sees no read or write past the buffer.
--
-- A message shorter than the receiver's buffer arrives unchanged as well, through
-- `recvBuf` and through `recvFromBuf` (idrnet_recvfrom_buf), and the bytes of the
-- buffer after it keep their values.
--
-- `recv` and `recvFrom` (idrnet_recv / idrnet_recvfrom) given a negative length fail
-- with EINVAL (22) and leave the pending byte for the next `recv`.
--
-- Single process over 127.0.0.1, as in Test35NetworkLoopback (which also says why
-- the port is fixed).

import Data.Either
import Network.Socket
import Network.Socket.Raw

port : Port
port = 34568

-- Send `len` bytes (1, 2, .. len) from `client` and read them on `server`.
roundTrip : Socket -> Socket -> Int -> IO String
roundTrip client server len = do
  out <- sock_alloc len
  traverse_ (\i => sock_poke out i (i + 1)) [0 .. len - 1]
  Right sent <- sendBuf client out len
    | Left e => sock_free out *> pure ("send failed: " ++ show e)
  sock_free out
  inp <- sock_alloc len
  Right got <- recvBuf server inp len
    | Left e => sock_free inp *> pure ("recv failed: " ++ show e)
  bytes <- traverse (sock_peek inp) [0 .. len - 1]
  sock_free inp
  pure ("sent " ++ show sent ++ ", received " ++ show got ++ ": " ++ show bytes)

-- Send `len` bytes (1, 2, .. len) with `put` and read them with `get` into a buffer of
-- 12 bytes that holds 101, 102, .. 112.
intoLarger : (put, get : BufPtr -> Int -> IO Bool) -> Int -> IO String
intoLarger put get len = do
  out <- sock_alloc len
  traverse_ (\i => sock_poke out i (i + 1)) [0 .. len - 1]
  True <- put out len
    | False => sock_free out *> pure "send failed"
  sock_free out
  inp <- sock_alloc 12
  traverse_ (\i => sock_poke inp i (i + 101)) [0 .. 11]
  True <- get inp 12
    | False => sock_free inp *> pure "recv failed"
  bytes <- traverse (sock_peek inp) [0 .. 11]
  sock_free inp
  pure (show bytes)

udpPort : Port
udpPort = 34569

localhost : SocketAddress
localhost = Hostname "127.0.0.1"

main : IO ()
main = do
  Right serverSock <- socket AF_INET Stream 0
    | Left err => putStrLn ("server socket failed: " ++ show err)
  _ <- bind serverSock (Just (Hostname "127.0.0.1")) port
  _ <- listen serverSock
  Right clientSock <- socket AF_INET Stream 0
    | Left err => putStrLn ("client socket failed: " ++ show err)
  _ <- connect clientSock (Hostname "127.0.0.1") port
  Right (acceptedSock, _) <- accept serverSock
    | Left err => putStrLn ("accept failed: " ++ show err)
  for_ [1 .. 9] $ \len => do
    r <- roundTrip clientSock acceptedSock len
    putStrLn ("length " ++ show len ++ " -- " ++ r)
  for_ [1 .. 9] $ \len => do
    r <- intoLarger (\p, n => isRight <$> sendBuf clientSock p n)
                    (\p, n => isRight <$> recvBuf acceptedSock p n) len
    putStrLn ("recvBuf, " ++ show len ++ " of 12 -- " ++ r)
  Right udpIn <- socket AF_INET Datagram 0
    | Left err => putStrLn ("datagram socket failed: " ++ show err)
  _ <- bind udpIn (Just localhost) udpPort
  Right udpOut <- socket AF_INET Datagram 0
    | Left err => putStrLn ("datagram socket failed: " ++ show err)
  for_ [1 .. 9] $ \len => do
    r <- intoLarger (\p, n => isRight <$> sendToBuf udpOut localhost udpPort p n)
                    (\p, n => isRight <$> recvFromBuf udpIn p n) len
    putStrLn ("recvFromBuf, " ++ show len ++ " of 12 -- " ++ r)
  close udpOut
  close udpIn
  _ <- send clientSock "x"
  r1 <- recv acceptedSock (-1)
  putStrLn ("recv -1 -- " ++ either show (const "succeeded") r1)
  r2 <- recvFrom acceptedSock (-1)
  putStrLn ("recvFrom -1 -- " ++ either show (const "succeeded") r2)
  r3 <- recv acceptedSock 1
  putStrLn ("recv 1 -- " ++ either show (show . fst) r3)
  close clientSock
  close acceptedSock
  close serverSock
  putStrLn "done"

module Network.HTTP.Client.Curl.TextBuffer

-- Copyright 2026, HATTORI Hiroki and contributors. All rights reserved.
-- Licensed under the BSD 3-Clause License.

-- Body capture into rc2base's `Data.TextBuffer`, an rc2 runtime type, so
-- this module is rc2-only (doc/http-client.md).

import Data.So
import Data.TextBuffer

import Network.HTTP.Client.Curl.Raw
import Network.HTTP.Client.Curl.Types

||| Same as `curlEasyPerformToBuffer`, decoding the body straight from
||| the captured bytes into a `TextBuffer` (one copy).
export
curlEasyPerformToTextBuffer : HasIO io => AnyPtr -> io (Maybe (CURLcode, TextBuffer))
curlEasyPerformToTextBuffer = curlEasyPerformCapture $ \raw, _ =>
    case choose (prim__nullAnyPtr raw == 0) of
         Left ok => Just <$> fromRawUtf8 raw ok
         Right _ => pure Nothing

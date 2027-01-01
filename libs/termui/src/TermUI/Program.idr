||| The Elm architecture on a terminal: a `Program` is a model, an `update`
||| from messages, a `view` built with the layout EDSL, and subscriptions.
||| `runProgram` owns the terminal: it decodes events into messages, applies
||| `update`, runs the commands, manages the keyboard focus and redraws only
||| what changed. A child component is embedded with `mapNode`, `mapCmd` and
||| `mapSub` over its own messages.
|||
||| Copyright 2026, HATTORI Hiroki and contributors. All rights reserved.
||| Licensed under the BSD 3-Clause License.
module TermUI.Program

import Data.Buffer
import Data.IORef
import TermUI.Len
import Data.List
import Data.Maybe
import Control.Task
import Control.Task.Scheduler
import System.Console.Xterm
import System.Posix.Errno
import System.Posix.Process
import System.Posix.Signal
import System.Posix.FileDesc
import System.Posix.Termios
import System.Posix.Time
import TermUI.Frame
import TermUI.Graphics
import TermUI.Input
import TermUI.Layout
import TermUI.Loop
import TermUI.Node
import TermUI.Output
import TermUI.Style
import TermUI.Terminal

%default covering

-------------------------------------------------------------------------------
-- Commands and subscriptions

||| What `update` asks the runtime to do.
public export
data Cmd msg
  = NoCmd
  | Batch (List (Cmd msg))
  | Quit
  | Emit msg                     -- queue a message
  | After Nat msg                -- deliver a message after some milliseconds
  | Perform (IO msg)             -- run an action now and deliver its result
  | Suspend                      -- stop the program, as Ctrl-Z does in a shell
  | SetClipboard String          -- put a text in the clipboard of the desktop (OSC 52; terminals may ignore it)
  | RunTask (Task msg)           -- run a task beside the program; the message it ends with is delivered
  | RunTaskAs String (Task msg)  -- the same, with a name: a running task of that name is given up first
  | CancelTask String            -- give up the task of that name

||| What a model listens to; `subs` is re-evaluated after every update.
public export
data Sub msg
  = OnInput (Input -> Maybe msg)       -- keys the focused node did not take, and pastes
  | OnMouse (MouseEvent -> Maybe msg)  -- also turns mouse reporting on
  | MouseFocus                         -- clicks move the focus, the wheel goes to the node under the pointer; turns reporting on
  | OnResize (Len -> Len -> msg)
  | OnPictures (PictureMode -> msg)      -- how the terminal shows pictures: at the start, and when that changes
  | Every String Nat msg               -- a key naming the timer, the period in ms, the message
  | OnTerminate msg                    -- SIGINT, SIGTERM or SIGHUP; without it they quit
  | MinSize Len Len (Len -> Len -> Node msg)  -- below these columns and rows the view gives way to this, built from the size there is; the focus waits for the view

export covering
mapCmd : (a -> b) -> Cmd a -> Cmd b
mapCmd _ NoCmd = NoCmd
mapCmd f (Batch cs) = Batch (map (mapCmd f) cs)
mapCmd _ Quit = Quit
mapCmd f (Emit m) = Emit (f m)
mapCmd f (After ms m) = After ms (f m)
mapCmd f (Perform io) = Perform (map f io)
mapCmd _ Suspend = Suspend
mapCmd _ (SetClipboard t) = SetClipboard t
mapCmd f (RunTask t) = RunTask (map f t)
mapCmd f (RunTaskAs k t) = RunTaskAs k (map f t)
mapCmd _ (CancelTask k) = CancelTask k

export
mapSub : (a -> b) -> Sub a -> Sub b
mapSub f (OnInput g) = OnInput (map f . g)
mapSub f (OnMouse g) = OnMouse (map f . g)
mapSub _ MouseFocus = MouseFocus
mapSub f (OnResize g) = OnResize (\c, r => f (g c r))
mapSub f (OnPictures g) = OnPictures (f . g)
mapSub f (Every k ms m) = Every k ms (f m)
mapSub f (OnTerminate m) = OnTerminate (f m)
mapSub f (MinSize w h n) = MinSize w h (\c, r => mapNode f (n c r))

||| A notice for `MinSize w h`: the terminal is `cols` x `rows` and needs to
||| be at least `w` x `h`. A program in another language words its own.
export
sizeNotice : (w, h : Len) -> (cols, rows : Len) -> Node msg
sizeNotice w h cols rows =
  text ("The terminal is too small (" ++ show cols ++ " x " ++ show rows
        ++ "). Please make it at least " ++ show w ++ " x " ++ show h ++ ".")

||| The notice of the first `MinSize` that the size does not meet, if any.
export
noticeAt : (cols, rows : Len) -> List (Sub msg) -> Maybe (Node msg)
noticeAt cols rows subs =
  case mapMaybe tooSmall subs of
    (n :: _) => Just n
    [] => Nothing
  where
    tooSmall : Sub msg -> Maybe (Node msg)
    tooSmall (MinSize w h n) = if cols < w || rows < h then Just (n cols rows) else Nothing
    tooSmall _ = Nothing

||| The view, or the notice of the first `MinSize` that the size does not meet.
export
viewAt : (cols, rows : Len) -> List (Sub msg) -> Lazy (Node msg) -> Node msg
viewAt cols rows subs v = fromMaybe v (noticeAt cols rows subs)

||| Put the timers of a component's subscriptions under a name of their own:
||| two components may then use the same `Every` key. Apply it to the whole
||| list the component returns, after `mapSub`. Within one scope a key names
||| one timer; the set of keys should stay bounded, for the runtime remembers each.
export
scopeSub : (scope : String) -> Sub msg -> Sub msg
scopeSub scope (Every k ms m) = Every (scope ++ "\x1f" ++ k) ms m
scopeSub _ s = s

-------------------------------------------------------------------------------
-- Program

public export
record Program model msg where
  constructor MkProgram
  init : (model, Cmd msg)
  update : msg -> model -> (model, Cmd msg)
  view : model -> Node msg
  subs : model -> List (Sub msg)

-------------------------------------------------------------------------------
-- Focus

-------------------------------------------------------------------------------
-- Runtime

-- What the terminal has answered to `graphicsQuery` so far.
record Abilities where
  constructor MkAbilities
  kitty : Bool
  registers : Nat
  cell : Maybe (Len, Len)

record Env model msg where
  constructor MkEnv
  prog : Program model msg
  loop : Loop
  term : Terminal
  output : FileDesc
  modelRef : IORef model
  focus : IORef Nat
  handlers : IORef (List (Input -> Maybe msg))
  prev : IORef (Maybe Frame)
  size : IORef (Len, Len)
  quit : IORef Bool
  oneShots : IORef (List (Nat, msg))
  nextShot : IORef Nat
  everys : IORef (List (String, Nat))     -- (key, period) of the running timers
  keyIds : IORef (List (String, Nat))     -- the timer id of every key seen
  queue : IORef (List msg)                -- messages waiting for `update`, first first
  draining : IORef Bool
  mouseOn : IORef Bool
  skipResume : IORef Nat                  -- batches left in which an EResume is the SIGCONT that ended our own Suspend
  rects : IORef (List (Nat, Rect))
  clicks : IORef (List (MouseEvent -> Maybe msg))  -- the handlers of the clickables of the view, in tree order
  clickRects : IORef (List (Nat, Rect))            -- where they are, cut to what is visible
  shownCursor : IORef (Maybe (Bool, Len, Len))
  focusKey : IORef (Maybe String)         -- the key of the focused node, found again when the view changes
  focusKeys : IORef (List (Maybe String)) -- the keys of the focusables of the view, in tree order
  lastClick : IORef (Maybe LastClick)
  sched : Scheduler                       -- runs the tasks of `RunTask`
  tasks : IORef (List (String, TaskHandle)) -- the named tasks
  tmux : Bool                             -- whether the terminal is tmux
  depth : ColorDepth                      -- how many colours the terminal shows
  graphics : IORef Graphics               -- how it shows pictures
  mode : IORef PictureMode                -- the same as the program was told it
  asked : IORef (Maybe Abilities)         -- what it has told of that, once the view has had a picture
  held : IORef (List Bits32)              -- the pictures kitty was given

-- The timer id of an `Every` key, the same for as long as the program runs.
everyId : Env model msg -> String -> IO Nat
everyId env key = do
  ids <- readIORef env.keyIds
  case lookup key ids of
    Just i => pure i
    Nothing => do
      let i = length ids
      writeIORef env.keyIds (ids ++ [(key, i)])
      pure i

-- Leave the terminal to others, without the pictures it was given.
leaveEnv : Env model msg -> IO ()
leaveEnv env = do
  dropAnswers env.loop
  held <- readIORef env.held
  _ <- writeString env.output (forgetPictures held)
  closeTerminal env.term

-- After a stop the terminal is as the shell left it: raw mode, the alternate
-- screen, the mouse and the whole picture are done again.
resumeEnv : Env model msg -> IO ()
resumeEnv env = do
  resumeTerminal env.term
  missed <- missedAnswers env.loop
  when missed $ writeIORef env.asked Nothing
  writeIORef env.held []
  writeIORef env.mouseOn False
  writeIORef env.prev Nothing
  writeIORef env.shownCursor Nothing

mutual
  -- Messages are handled in the order they were sent, one `update` at a time:
  -- what `Emit` and `Perform` produce while one is handled waits its turn.
  dispatch : Env model msg -> msg -> IO ()
  dispatch env m = do
    modifyIORef env.queue (++ [m])
    busy <- readIORef env.draining
    unless busy $ do
      writeIORef env.draining True
      drain env
      writeIORef env.draining False

  drain : Env model msg -> IO ()
  drain env = do
    q <- readIORef env.queue
    case q of
      [] => pure ()
      (m :: rest) => do
        writeIORef env.queue rest
        stopped <- readIORef env.quit
        if stopped
           then writeIORef env.queue []
           else do
             model <- readIORef env.modelRef
             let (model', cmd) = env.prog.update m model
             writeIORef env.modelRef model'
             runCmd env cmd
             drain env

  runCmd : Env model msg -> Cmd msg -> IO ()
  runCmd _ NoCmd = pure ()
  runCmd env (Batch cs) = go cs
    where
      go : List (Cmd msg) -> IO ()
      go [] = pure ()
      go (c :: rest) = do
        q <- readIORef env.quit
        if q then pure () else runCmd env c *> go rest
  runCmd env Quit = writeIORef env.quit True
  runCmd env (RunTask t) = submit env.sched (Seq t (\m => Pinned (dispatch env m)))
  runCmd env (RunTaskAs key t) = do
    runCmd env (CancelTask key)
    h <- submitHandle env.sched (Seq t (\m => Pinned (dispatch env m)))
    modifyIORef env.tasks ((key, h) ::)
  runCmd env (CancelTask key) = do
    ts <- readIORef env.tasks
    let (gone, kept) = partition (\(k, _) => k == key) ts
    writeIORef env.tasks kept
    traverse_ (cancelTask . snd) gone
  runCmd env (SetClipboard text) = ignore (writeString env.output (setClipboard Clipboard text))
  runCmd env (Emit m) = dispatch env m
  runCmd env (After ms m) = do
    n <- readIORef env.nextShot
    writeIORef env.nextShot (n + 1)
    modifyIORef env.oneShots ((n, m) ::)
    ignore (addOneShot env.loop n ms)
  runCmd env (Perform io) = io >>= dispatch env
  runCmd env Suspend = do
    leaveEnv env
    -- the whole process group, as the terminal's Ctrl-Z would: a program started by
    -- another one (`--exec`, a shell script) stops with it, and the shell sees the job stop
    stopped <- kill (MkProcessID 0) SIGSTOP
    -- the SIGCONT that ended the stop is waiting in the signalfd
    writeIORef env.skipResume (either (const 0) (const 2) stopped)
    resumeEnv env
    refreshSize env

  -- Show pictures in another way, and tell the program if it is one.
  setMode : Env model msg -> PictureMode -> IO ()
  setMode env new = do
    old <- readIORef env.mode
    unless (old == new) $ do
      writeIORef env.mode new
      writeIORef env.graphics (case new of
                                 Images g => g
                                 _ => Dots)
      model <- readIORef env.modelRef
      traverse_ (\s => case s of
                         OnPictures g => dispatch env (g new)
                         _ => pure ()) (env.prog.subs model)

  -- The cells may have another size in pixels than when the terminal was asked:
  -- it is asked again if it does not tell by itself.
  refreshCell : Env model msg -> IO ()
  refreshCell env = do
    px <- cellPixels env.term
    mode <- readIORef env.mode
    case (px, mode) of
      (Nothing, _) => writeIORef env.asked Nothing
      (Just (w, h), Images (Sixel _ _ n)) => setMode env (Images (Sixel w h n))
      (Just (w, h), Images (Placeholders _ _)) => setMode env (Images (Placeholders w h))
      _ => pure ()

  -- The terminal may have been resized while the program was stopped, when
  -- nobody told it.
  refreshSize : Env model msg -> IO ()
  refreshSize env = do
    (c, r) <- terminalSize env.term
    old <- readIORef env.size
    unless ((c, r) == old) $ applyResize env c r

  applyResize : Env model msg -> Len -> Len -> IO ()
  applyResize env c r = do
    writeIORef env.size (c, r)
    refreshCell env
    writeIORef env.prev Nothing
    writeIORef env.shownCursor Nothing
    model <- readIORef env.modelRef
    traverse_ (\s => case s of
                       OnResize g => dispatch env (g c r)
                       _ => pure ()) (env.prog.subs model)

-- Run `act` and then handle the queued messages: what several `dispatch`es
-- inside `act` send is handled in the order sent, and what that produces after it.
batching : Env model msg -> IO () -> IO ()
batching env act = do
  busy <- readIORef env.draining
  if busy
     then act
     else do
       writeIORef env.draining True
       act
       drain env
       writeIORef env.draining False

-- Build the view for the current model and focus; the handlers are the ones
-- of this very view, so they are refreshed after every event. A focus that has a
-- key stays with the widget of that key; otherwise it is an index.
currentView : Env model msg -> IO (Node msg)
currentView env = do
  model <- readIORef env.modelRef
  focus0 <- readIORef env.focus
  fkey <- readIORef env.focusKey
  (cols, rows) <- readIORef env.size
  case noticeAt cols rows (env.prog.subs model) of
    -- The view is not built while a notice of `MinSize` takes its place, and
    -- the focus is kept as it is, for the view when the screen grows again.
    -- A notice is not meant to hold focusables; any it has get no keys.
    Just notice => do
      writeIORef env.handlers []
      clicked (fst (resolve 0 notice))
    Nothing => withView focus0 fkey (env.prog.view model) >>= clicked
  where
    -- Mark the box of every `Clickable` with its number, so that its place can
    -- be found after the layout, and keep the handlers in that order.
    clicked : Node msg -> IO (Node msg)
    clicked root = do
      let (n, cs, _) = mark 0 root
      writeIORef env.clicks cs
      pure n
      where
        tagClick : Nat -> Node msg -> Node msg
        tagClick i (Box p ks) =
          case p.pClick of
            Nothing => Box ({ pClick := Just i } p) ks
            Just _ => Box ({ pClick := Just i } defaultProps) [Box p ks]
        tagClick i n = Box ({ pClick := Just i } defaultProps) [n]

        mutual
          mark : Nat -> Node msg -> (Node msg, List (MouseEvent -> Maybe msg), Nat)
          mark i (Clickable h n) =
            let (inner, cs, next) = mark (i + 1) n in (tagClick i inner, h :: cs, next)
          mark i (Box p kids) =
            let (kids', cs, next) = markList i kids in (Box p kids', cs, next)
          mark i n = (n, [], i)

          markList : Nat -> List (Node msg) -> (List (Node msg), List (MouseEvent -> Maybe msg), Nat)
          markList i [] = ([], [], i)
          markList i (k :: ks) =
            let (k', cs, i') = mark i k
                (ks', cs', i'') = markList i' ks
            in (k' :: ks', cs ++ cs', i'')

    indexOf : Maybe String -> List (Maybe String) -> Nat -> Maybe Nat
    indexOf _ [] _ = Nothing
    indexOf k (x :: xs) i = if x == k then Just i else indexOf k xs (S i)

    -- Replace every `Focusable` by its body, built for the focused one of them;
    -- returns the handlers and the keys in tree order.
    resolve : (focus : Nat) -> Node msg -> (Node msg, List (Input -> Maybe msg), List (Maybe String))
    resolve focus root = let (n, hs, ks, _) = go 0 root in (n, hs, ks)
      where
        -- The box of a focusable is marked, so that its place can be found after
        -- the layout; a node that is not a box (or is marked already) gets one.
        tag : Nat -> Node msg -> Node msg
        tag i (Box p ks) =
          case p.pTag of
            Nothing => Box ({ pTag := Just i } p) ks
            Just _ => Box ({ pTag := Just i } defaultProps) [Box p ks]
        tag i n = Box ({ pTag := Just i } defaultProps) [n]

        mutual
          go : Nat -> Node msg -> (Node msg, List (Input -> Maybe msg), List (Maybe String), Nat)
          go i n@(Text _ _ _) = (n, [], [], i)
          go i n@(CanvasView _) = (n, [], [], i)
          go i n@(PictureView _ _ _) = (n, [], [], i)
          go i n@(WithWidth _) = (n, [], [], i)
          go i (Focusable key body h) =
            let (inner, hs, ks, next) = go (i + 1) (body (i == focus)) in
            (tag i inner, h :: hs, key :: ks, next)
          go i (Box p kids) =
            let (kids', hs, ks, next) = goList i kids in (Box p kids', hs, ks, next)
          go i (Clickable h n) =
            let (inner, hs, ks, next) = go i n in (Clickable h inner, hs, ks, next)

          goList : Nat -> List (Node msg) -> (List (Node msg), List (Input -> Maybe msg), List (Maybe String), Nat)
          goList i [] = ([], [], [], i)
          goList i (k :: ks) =
            let (k', hs, kk, i') = go i k
                (ks', hs', kk', i'') = goList i' ks
            in (k' :: ks', hs ++ hs', kk ++ kk', i'')

    withView : Nat -> Maybe String -> Node msg -> IO (Node msg)
    withView focus0 fkey view = do
      let first@(_, _, keys0) = resolve focus0 view
          count = length keys0
          byKey = fkey >>= \k => indexOf (Just k) keys0 0
          focus1 = fromMaybe focus0 byKey
          focus2 = if focus1 >= count && focus1 > 0 then count `minus` 1 else focus1
          (node, hs, keys) = if focus2 == focus0 then first else resolve focus2 view
      writeIORef env.focus focus2
      writeIORef env.handlers hs
      writeIORef env.focusKeys keys
      writeIORef env.focusKey (join (getAt focus2 keys))
      pure node

-- Move the focus to the focusable `i` of the view, and remember its key.
setFocus : Env model msg -> Nat -> IO ()
setFocus env i = do
  writeIORef env.focus i
  keys <- readIORef env.focusKeys
  writeIORef env.focusKey (join (getAt i keys))

draw : Env model msg -> IO ()
draw env = do
  node <- currentView env
  (w, h) <- readIORef env.size
  graphics <- readIORef env.graphics
  (frame, laid) <- renderLaidFor graphics node w h
  let (rects, clickRects, cursor) = scan (MkRect 0 0 w h) laid
      (x, y) = fromMaybe (0, h `monus` 1) cursor
      target = (isJust cursor, x, y)
  writeIORef env.rects rects
  writeIORef env.clickRects clickRects
  old <- readIORef env.prev
  update <- frameUpdate env.tmux graphics env.depth old frame
  pictures <- readIORef frame.pictures
  let out = update.erase ++ update.cells
  shown <- readIORef env.shownCursor
  -- the diff leaves the cursor wherever it wrote last; an input method puts its
  -- window at the cursor, so it is put back where the user is typing
  if out == "" && shown == Just target
     then writeIORef env.prev (Just frame)
     else do
       r <- write graphics update pictures (cursorSequence target)
       writeIORef env.prev (either (const Nothing) (const (Just frame)) r)
       writeIORef env.shownCursor (either (const Nothing) (const (Just target)) r)
  unless (null pictures) ask
  where
    inOrder : List (IO (Either Errno ())) -> IO (Either Errno ())
    inOrder [] = pure (Right ())
    inOrder (a :: rest) = a >>= either (pure . Left) (const (inOrder rest))

    -- The text of the update and its pictures, in the order the way of showing
    -- them needs: kitty has to have a picture before the characters that show it
    -- (and may drop it when the screen is erased), Sixel draws on top of blanks.
    write : Graphics -> Update -> List Placed -> (cursor : String) -> IO (Either Errno ())
    write Dots u _ cursor = writeString env.output (u.erase ++ u.cells ++ cursor)
    write (Sixel cw ch registers) u pictures cursor = do
      bytes <- newBytes
      traverse_ (\patch => traverse_ (\p => drawPatch bytes env.tmux cw ch registers p patch)
                                     (find (\p => p.key == patch.corner.key) pictures))
                (if env.tmux then patchesDown u.pictured else patches u.pictured)
      inOrder [ writeString env.output (u.erase ++ u.cells)
              , contents bytes >>= writeBuffer env.output
              , writeString env.output cursor ]
    write (Placeholders cw ch) u pictures cursor = do
      held <- readIORef env.held
      let keys = map key pictures
          gone = filter (\k => not (elem k keys)) held
          there = if u.erase == "" then held else []
      bytes <- newBytes
      traverse_ (sendPicture bytes cw ch) (filter (\p => not (elem p.key there)) pictures)
      writeIORef env.held keys
      inOrder [ writeString env.output u.erase
              , contents bytes >>= writeBuffer env.output
              , writeString env.output (u.cells ++ forgetPictures gone ++ cursor) ]

    -- The first picture is what makes the terminal worth asking.
    ask : IO ()
    ask = do
      asked <- readIORef env.asked
      mode <- readIORef env.mode
      unless (isJust asked || mode == HalfBlocks NotAsked) $ do
        -- 256 is what terminals with Sixel have that do not tell
        writeIORef env.asked (Just (MkAbilities False 256 Nothing))
        expectAnswers env.loop
        ignore (writeString env.output (graphicsQuery env.tmux))

    -- Where the focusables are (in tree order), cut to what is visible, and where
    -- the terminal cursor goes.
    scan : Rect -> Laid -> (List (Nat, Rect), List (Nat, Rect), Maybe (Len, Len))
    scan _ (LText _ _ _) = ([], [], Nothing)
    scan _ (LCanvas _ _) = ([], [], Nothing)
    scan _ (LPicture _ _ _) = ([], [], Nothing)
    scan clip (LBox r p kids) =
      let own = maybe [] (\i => [(i, within r clip)]) p.pTag
          ownClick = maybe [] (\i => [(i, within r clip)]) p.pClick
          cursor = if p.pCursor then Just (r.x, r.y) else Nothing
          (rs, cs, c) = scanAll (within (innerRect p r) clip) kids
      in (own ++ rs, ownClick ++ cs, maybe c Just cursor)
      where
        -- The part of `a` inside `b`.
        within : Rect -> Rect -> Rect
        within a b =
          let x0 = max a.x b.x
              y0 = max a.y b.y
              x1 = min (a.x + a.w) (b.x + b.w)
              y1 = min (a.y + a.h) (b.y + b.h)
          in MkRect x0 y0 (x1 `monus` x0) (y1 `monus` y0)

        scanAll : Rect -> List Laid -> (List (Nat, Rect), List (Nat, Rect), Maybe (Len, Len))
        scanAll _ [] = ([], [], Nothing)
        scanAll inner (k :: ks) =
          let (r1, k1, c1) = scan inner k
              (r2, k2, c2) = scanAll inner ks
          in (r1 ++ r2, k1 ++ k2, maybe c1 Just c2)

    cursorSequence : (Bool, Len, Len) -> String
    cursorSequence (visible, x, y) =
      "\ESC[" ++ show (y + 1) ++ ";" ++ show (x + 1) ++ "H" ++ cursorVisible visible

onInput : Env model msg -> Input -> IO ()
onInput env (Mouse raw) = do
  e <- counted
  model <- readIORef env.modelRef
  let subs = env.prog.subs model
  when (any isMouseFocus subs) $ do
    rects <- readIORef env.rects
    case last' (filter (\(_, r) => inside r e.column e.row) rects) of
      Nothing => pure ()
      Just (i, r) => do
        when (isLeftDown e) $ setFocus env i
        hs <- readIORef env.handlers
        -- the handler sees the position relative to the top left of its node
        let rel = { column := e.column `monus` r.x, row := e.row `monus` r.y } e
        traverse_ (dispatch env) (getAt i hs >>= \h => h (Mouse rel))
  -- the innermost clickable under the pointer (or the one drawn last) gets it
  clickRects <- readIORef env.clickRects
  case last' (filter (\(_, r) => inside r e.column e.row) clickRects) of
    Nothing => pure ()
    Just (i, r) => do
      cs <- readIORef env.clicks
      let rel = { column := e.column `monus` r.x, row := e.row `monus` r.y } e
      traverse_ (dispatch env) (getAt i cs >>= \h => h rel)
  traverse_ (dispatch env) (mapMaybe (fromSub e) subs)
  where
    -- the press of the left button knows which click of a run it is
    counted : IO MouseEvent
    counted = do
      Right t <- clock_gettime CLOCK_MONOTONIC
        | Left _ => pure raw
      let now = cast (t.tvSec * 1000 + t.tvNsec `div` 1000000)
      last <- readIORef env.lastClick
      let (e, next) = countClick last now raw
      writeIORef env.lastClick next
      pure e

    fromSub : MouseEvent -> Sub msg -> Maybe msg
    fromSub e (OnMouse g) = g e
    fromSub _ _ = Nothing

    isMouseFocus : Sub msg -> Bool
    isMouseFocus MouseFocus = True
    isMouseFocus _ = False

    isLeftDown : MouseEvent -> Bool
    isLeftDown ev = case (ev.button, ev.action) of
                      (LeftButton, ButtonDown) => True
                      _ => False

    inside : Rect -> Len -> Len -> Bool
    inside r c rw = c >= r.x && c < r.x + r.w && rw >= r.y && rw < r.y + r.h

onInput env inp = do
  hs <- readIORef env.handlers
  f <- readIORef env.focus
  let taken = (\h => h inp) =<< getAt f hs
  case taken of
    Just m => dispatch env m
    Nothing =>
      if isTab inp && not (null hs)
         then moveFocus (not (isBackTab inp))
         else do
           model <- readIORef env.modelRef
           traverse_ (dispatch env) (mapMaybe (fromSub inp) (env.prog.subs model))
  where
    isTab : Input -> Bool
    isTab (Press KTab _) = True
    isTab (Press KBackTab _) = True
    isTab _ = False

    isBackTab : Input -> Bool
    isBackTab (Press KBackTab _) = True
    isBackTab (Press KTab m) = m.shift
    isBackTab _ = False

    fromSub : Input -> Sub msg -> Maybe msg
    fromSub i (OnInput g) = g i
    fromSub _ _ = Nothing

    moveFocus : Bool -> IO ()
    moveFocus forward = do
      hs <- readIORef env.handlers
      f <- readIORef env.focus
      let n = length hs
      when (n > 0) $
        setFocus env (if forward then (if f + 1 >= n then 0 else f + 1) else (if f == 0 then n `minus` 1 else f `minus` 1))

onAnswer : Env model msg -> Answer -> IO ()
onAnswer env answer =
  case answer of
    KittyGraphics ok => note { kitty := ok }
    CellPixels w h => note { cell := if w > 0 && h > 0 then Just (w, h) else Nothing }
    ColourRegisters n => note { registers := n }
    -- the last answer: the terminal shows pictures the best way it has told of
    DeviceAttributes attributes => do
      asked <- readIORef env.asked
      told <- cellPixels env.term
      traverse_ (\a => decide (choose (elem sixelAttribute attributes) a (told <|> a.cell))) asked
  where
    note : (Abilities -> Abilities) -> IO ()
    note f = modifyIORef env.asked (map f)

    -- What is on the screen for another size of the cells does not stay.
    decide : PictureMode -> IO ()
    decide new = do
      old <- readIORef env.graphics
      setMode env new
      now <- readIORef env.graphics
      unless (old == Dots || old == now) $ writeIORef env.prev Nothing

    -- A terminal with both may not show kitty's pictures by characters, which
    -- its answers do not tell, so Sixel comes first.
    choose : (sixel : Bool) -> Abilities -> Maybe (Len, Len) -> PictureMode
    choose True a (Just (w, h)) =
      Images (Sixel w h (if env.tmux then min tmuxRegisters a.registers else a.registers))
    choose True _ Nothing = HalfBlocks NoCellSize
    choose False a size =
      if a.kitty then Images (uncurry Placeholders (fromMaybe (10, 20) size)) else HalfBlocks NoProtocol

onEvent : Env model msg -> Event -> IO ()
onEvent env (EInput i) = onInput env i
onEvent env (EAnswer a) = onAnswer env a
onEvent env (EResize c r) = applyResize env c r
onEvent env (ETimer (Ticker ident)) = do
  model <- readIORef env.modelRef
  ids <- readIORef env.keyIds
  traverse_ (\s => case s of
                     Every k _ m => if lookup k ids == Just ident then dispatch env m else pure ()
                     _ => pure ()) (env.prog.subs model)
onEvent env (ETimer (Shot ident)) = do
  shots <- readIORef env.oneShots
  cancelTimer env.loop (Shot ident)
  case lookup ident shots of
    Nothing => pure ()
    Just m => do
      writeIORef env.oneShots (filter (\(i, _) => i /= ident) shots)
      dispatch env m
onEvent _ (ETimer EscapeKey) = pure ()
onEvent env EResume = do
  skip <- readIORef env.skipResume
  writeIORef env.skipResume 0
  when (skip == 0) $ resumeEnv env *> refreshSize env
onEvent env ESuspend = runCmd env Suspend
onEvent env (EReady _) = ignore (turn env.sched 0)
onEvent env ETerminate = do
  model <- readIORef env.modelRef
  case mapMaybe terminating (env.prog.subs model) of
    [] => writeIORef env.quit True
    ms => traverse_ (dispatch env) ms
  where
    terminating : Sub msg -> Maybe msg
    terminating (OnTerminate m) = Just m
    terminating _ = Nothing
onEvent env EEndOfInput = writeIORef env.quit True

loopUntilQuit : Env model msg -> IO ()
loopUntilQuit env = do
  syncTimers
  syncMouse
  draw env
  -- a view that has just got its first clickable turns reporting on now
  syncMouse
  evs <- waitEvents env.loop (-1)
  handleAll evs
  -- the SIGCONT of our own Suspend comes in the next batch, or never
  modifyIORef env.skipResume (`minus` 1)
  q <- readIORef env.quit
  if q then pure () else loopUntilQuit env
  where
    -- The handlers of a later event see the model the earlier ones made, and
    -- nothing is handled after a Quit.
    handleAll : List Event -> IO ()
    handleAll [] = pure ()
    handleAll (e :: es) = do
      batching env (onEvent env e)
      q <- readIORef env.quit
      if q then pure () else currentView env *> handleAll es

    -- Start, stop and retime the timers the current subscriptions ask for.
    syncTimers : IO ()
    syncTimers = do
      model <- readIORef env.modelRef
      let wanted = nubBy (\a, b => fst a == fst b) (mapMaybe period (env.prog.subs model))
      active <- readIORef env.everys
      traverse_ (\(k, _) => everyId env k >>= \i => cancelTimer env.loop (Ticker i)) (filter (\a => not (elem a wanted)) active)
      traverse_ (\(k, ms) => do i <- everyId env k
                                ignore (addTimer env.loop i ms)) (filter (\w => not (elem w active)) wanted)
      writeIORef env.everys wanted
      where
        period : Sub msg -> Maybe (String, Nat)
        period (Every k ms _) = Just (k, ms)
        period _ = Nothing

    -- Mouse reporting is on while a subscription or a clickable of the view
    -- (as last built) wants it.
    syncMouse : IO ()
    syncMouse = do
      model <- readIORef env.modelRef
      cs <- readIORef env.clicks
      let wantMouse = any isMouse (env.prog.subs model) || not (null cs)
      was <- readIORef env.mouseOn
      when (wantMouse /= was) $ do
        setMouseReporting env.output wantMouse
        writeIORef env.mouseOn wantMouse
      where
        isMouse : Sub msg -> Bool
        isMouse (OnMouse _) = True
        isMouse MouseFocus = True
        isMouse _ = False


||| Run a program on a terminal (the descriptors must be a terminal in the
||| calling thread's session) until it asks to `Quit`, and return the final
||| model. The terminal is restored before returning.
export
runProgramOn : (input : FileDesc) -> (output : FileDesc) -> Program model msg -> IO (Either Errno model)
runProgramOn input output prog = do
  True <- isatty input
    | False => pure (Left ENOTTY)
  True <- isatty output
    | False => pure (Left ENOTTY)
  Right loop <- newLoop input output
    | Left e => pure (Left e)
  Right sched <- newSchedulerWith 4
    | Left e => closeLoop loop >> pure (Left e)
  Right () <- watchFd loop (pollFd sched)
    | Left e => closeScheduler sched >> closeLoop loop >> pure (Left e)
  Right term <- openTerminal input output
    | Left e => closeScheduler sched >> closeLoop loop >> pure (Left e)
  let (model0, cmd0) = prog.init
  size <- terminalSize term
  answers <- colorDepth >>= answersQuestions
  let mode0 = if answers then Undecided else HalfBlocks NotAsked
  env <- MkEnv prog loop term output <$> newIORef model0 <*> newIORef 0 <*> newIORef []
           <*> newIORef Nothing <*> newIORef size <*> newIORef False
           <*> newIORef [] <*> newIORef 0 <*> newIORef [] <*> newIORef [] <*> newIORef [] <*> newIORef False
           <*> newIORef False <*> newIORef 0 <*> newIORef [] <*> newIORef [] <*> newIORef [] <*> newIORef Nothing <*> newIORef Nothing <*> newIORef [] <*> newIORef Nothing <*> pure sched <*> newIORef [] <*> inTmux <*> colorDepth
           <*> newIORef Dots <*> newIORef mode0 <*> newIORef Nothing <*> newIORef []
  batching env $ do
    runCmd env cmd0
    -- the size is told to the program once at the start, as at every resize,
    -- and so is how pictures are shown
    traverse_ (\sub => case sub of
                         OnResize g => dispatch env (uncurry g size)
                         OnPictures g => dispatch env (g mode0)
                         _ => pure ()) (prog.subs model0)
  q <- readIORef env.quit
  when (not q) $ loopUntilQuit env
  leaveEnv env
  closeScheduler sched
  closeLoop loop
  Right <$> readIORef env.modelRef

||| `runProgramOn` the process's standard input and output
||| (`Left ENOTTY` when they are not a terminal).
export
runProgram : Program model msg -> IO (Either Errno model)
runProgram prog = do
  Right i <- primFdToFileDesc 0
    | Left e => pure (Left e)
  Right o <- primFdToFileDesc 1
    | Left e => pure (Left e)
  runProgramOn i o prog

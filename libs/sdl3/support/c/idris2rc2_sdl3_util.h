#pragma once

// The parts of the SDL3 binding that a `CExpr:` declaration cannot express:
// functions with out-parameters, the event storage and the one callback.
// Everything else is declared directly on SDL's own names in src/.
// See ../../doc/sdl3.md.

#include <idris2rc2_runtime.h>

#include <SDL3/SDL.h>

// Starts SDL with windows and events; false on another thread than the main
// one. Calls nest, and the last stop ends SDL altogether.
bool idris2rc2_sdl3_start(void);
void idris2rc2_sdl3_stop(void);

// width << 32 | height, or -1 on failure.
int64_t idris2rc2_sdl3_windowSize(SDL_Window *window);
int64_t idris2rc2_sdl3_windowPixelSize(SDL_Window *window);

// The value of an SDL_GLAttr of the current context, or -1 on failure.
int32_t idris2rc2_sdl3_glGetAttribute(int32_t attr);

// Does nothing when the context is current already; aborts when it cannot be.
void idris2rc2_sdl3_makeCurrent(SDL_Window *window, void *context);

// The next event, or NULL when there is none (or `timeoutMS` has passed; -1
// waits for ever). The event stays valid until the next call. Main thread
// only, as SDL's event queue is.
const SDL_Event *idris2rc2_sdl3_pollEvent(void);
const SDL_Event *idris2rc2_sdl3_waitEvent(int32_t timeoutMS);

// An event of `type` with nothing else set (SDL_EVENT_QUIT and the like).
bool idris2rc2_sdl3_pushEvent(uint32_t type);
bool idris2rc2_sdl3_pushKey(bool down, int32_t scancode, uint32_t key);

// Whether the key is held down. `scancode` is an index into SDL's table, which
// the Idris type `Scancode` proves.
bool idris2rc2_sdl3_isKeyDown(int32_t scancode);

// Runs `action : PrimIO ()` on the main thread, the next time it handles
// events (at once when called there). `wait` blocks until it has run.
bool idris2rc2_sdl3_runOnMain(IDRIS2RC2_Closure *action, bool wait);

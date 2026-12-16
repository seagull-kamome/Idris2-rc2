#pragma once

// Active lazy evaluations on the current thread. A frame belongs to the
// invocation that is evaluating its cell and is popped before it returns.
// Cell identity is its lazy object's address. The head slot is thread-local:
// acquire it on the evaluating thread and never share it with another.
typedef struct IDRIS2RC2_ForceFrame {
  const void *cell;
  struct IDRIS2RC2_ForceFrame *previous;
} IDRIS2RC2_ForceFrame;

IDRIS2RC2_ForceFrame **idris2rc2_force_frames_v1(void);

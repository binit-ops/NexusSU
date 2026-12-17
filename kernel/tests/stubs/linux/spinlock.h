#pragma once
#include <stdbool.h>
/* `bool` normally comes from linux/types.h, pulled in transitively; this is
 * the first header kernel_nexussu_state.c includes, so it's as good a
 * place as any to make sure `bool` is available throughout the file. */
/* The real kernel's locking is irrelevant to the logic this harness tests
 * (it runs single-threaded), so these are no-ops that keep the call sites
 * in kernel_nexussu_state.c compiling unchanged. */

typedef int spinlock_t;
#define DEFINE_SPINLOCK(name) spinlock_t name = 0

#define spin_lock_irqsave(lock, flags) do { (void)(lock); (flags) = 0; } while (0)
#define spin_unlock_irqrestore(lock, flags) do { (void)(lock); (void)(flags); } while (0)
#define spin_lock(lock) do { (void)(lock); } while (0)
#define spin_unlock(lock) do { (void)(lock); } while (0)

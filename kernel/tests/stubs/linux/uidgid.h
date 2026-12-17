#pragma once
/* Minimal stand-in for the real kernel header, just enough for
 * kernel_nexussu_state.c's own logic to compile and run in userspace. */
#include <sys/types.h>

typedef struct {
	uid_t val;
} kuid_t;

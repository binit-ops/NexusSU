#pragma once
/* The real kernel ships its own string.h, but its signatures match libc's
 * for everything kernel_nexussu_state.c actually uses (strstr, strncmp,
 * strlen, memset), so just forward to the host's. */
#include <string.h>

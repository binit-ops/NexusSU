/* Backing storage for the current_uid() stub declared in
 * stubs/linux/sched.h. Lives in its own translation unit so both
 * kernel_nexussu_state.c and the test driver see the same value when the
 * driver calls test_set_current_uid(). */
#include "linux/uidgid.h"

static kuid_t g_current_uid = {0};

kuid_t current_uid(void) {
	return g_current_uid;
}

void test_set_current_uid(uid_t uid) {
	g_current_uid.val = uid;
}

#pragma once
#include <string.h>

/* __user is a real kernel address-space qualifier (sparse/compiler
 * annotation); it compiles away to nothing on a normal build and has no
 * meaning in userspace, where "user" and "kernel" pointers are the same
 * thing. */
#define __user

static inline long copy_from_user(void *to, const void *from, unsigned long n) {
	memcpy(to, from, n);
	return 0;
}

static inline long copy_to_user(void *to, const void *from, unsigned long n) {
	memcpy(to, from, n);
	return 0;
}

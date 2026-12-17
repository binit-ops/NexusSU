#pragma once
#include <stdio.h>
#include "uidgid.h"

/* printk/KERN_ERR normally arrive transitively through other kernel
 * headers; stubbed here since this is the last of kernel_nexussu_state.c's
 * includes. */
#define KERN_ERR ""
#define printk(fmt, ...) printf(fmt, ##__VA_ARGS__)

/* current_uid() is implemented (with real, settable state) in
 * test_support.c so the test driver and kernel_nexussu_state.c -- compiled
 * as separate translation units -- see the same value. */
extern kuid_t current_uid(void);
extern void test_set_current_uid(uid_t uid);

#pragma once
/* The real wait queue blocks the calling task until condition becomes
 * true. There's nothing to block on in a single-threaded test harness, so
 * this just spins on the condition -- every test calls
 * nexussu_report_deny_exec() (which makes the condition true) before
 * nexussu_wait_for_deny_pid(), so it never actually iterates. */

typedef int wait_queue_head_t;
#define DECLARE_WAIT_QUEUE_HEAD(name) wait_queue_head_t name = 0

#define wait_event_interruptible(wq, condition) \
	do { (void)(wq); while (!(condition)) { } } while (0)

#define wake_up_interruptible(wq) do { (void)(wq); } while (0)

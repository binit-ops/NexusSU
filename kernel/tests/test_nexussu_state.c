/*
 * Userspace unit tests for kernel/kernel_nexussu_state.c.
 *
 * That file is pure, self-contained logic (an in-memory allowlist/denylist,
 * a couple of string-matching checks) wrapped in kernel-only plumbing
 * (spinlocks, copy_from/to_user, wait queues) that has nothing to do with
 * what the logic actually does. Normally that logic can only be exercised
 * by building and booting a whole patched kernel, which is slow and makes
 * it easy for a regression here to go unnoticed (as happened more than
 * once already). Compiling the real .c file against the stub headers in
 * tests/stubs/ lets these run as a plain command-line program, in CI, in
 * milliseconds, with no kernel involved.
 *
 * Build & run: see tests/run_tests.sh
 */
#include <stdio.h>
#include <string.h>
#include <stdbool.h>
#include "linux/uidgid.h"
#include "linux/utsname.h"

/* Prototypes for the real functions in kernel_nexussu_state.c. There's no
 * header to include here (the kernel source doesn't have one either --
 * include_linux_nexussu.h declares these as extern for kernel callers, but
 * also defines nexussu_escalate() inline using real kernel primitives we
 * don't stub, so we don't include it and just declare the same prototypes
 * ourselves instead). */
extern bool nexussu_is_granted(kuid_t uid);
extern void nexussu_add_trusted_uid(uid_t uid);
extern void nexussu_revoke_trusted_uid(uid_t uid);
extern bool nexussu_stealth_check(const char *filename);
extern void nexussu_set_manager_uid(uid_t uid);
extern bool nexussu_is_manager(uid_t uid);
extern bool nexussu_check_manager(void);
extern void nexussu_reset_manager(void);
extern bool nexussu_is_denied(kuid_t kuid);
extern void nexussu_add_deny_uid(uid_t uid);
extern void nexussu_remove_deny_uid(uid_t uid);
extern bool nexussu_hide_dir_check(const char *name, int namlen);
extern void nexussu_scrub_utsname(struct new_utsname *name);
extern void nexussu_report_deny_exec(pid_t pid);
extern int nexussu_wait_for_deny_pid(void);
extern void test_set_current_uid(uid_t uid);

static int g_failures = 0;
static int g_checks = 0;

#define CHECK(cond, msg) do { \
	g_checks++; \
	if (!(cond)) { \
		g_failures++; \
		printf("  FAIL: %s (line %d)\n", msg, __LINE__); \
	} \
} while (0)

static kuid_t kuid(uid_t v) { kuid_t k; k.val = v; return k; }

static void test_trusted_uid_allowlist(void) {
	printf("test_trusted_uid_allowlist\n");
	CHECK(!nexussu_is_granted(kuid(1001)), "uid not yet trusted should not be granted");
	nexussu_add_trusted_uid(1001);
	CHECK(nexussu_is_granted(kuid(1001)), "uid just added should be granted");
	CHECK(!nexussu_is_granted(kuid(1002)), "unrelated uid should still not be granted");
	nexussu_add_trusted_uid(1001); /* duplicate add should be a no-op, not a crash/double-entry */
	nexussu_revoke_trusted_uid(1001);
	CHECK(!nexussu_is_granted(kuid(1001)), "uid should no longer be granted after revoke");
	nexussu_revoke_trusted_uid(9999); /* revoking a uid that was never added should be harmless */
}

static void test_deny_uid_list(void) {
	printf("test_deny_uid_list\n");
	CHECK(!nexussu_is_denied(kuid(2001)), "uid not yet denied should not be denied");
	nexussu_add_deny_uid(2001);
	CHECK(nexussu_is_denied(kuid(2001)), "uid just added to denylist should be denied");
	nexussu_remove_deny_uid(2001);
	CHECK(!nexussu_is_denied(kuid(2001)), "uid should no longer be denied after removal");
}

static void test_manager_registration(void) {
	printf("test_manager_registration\n");
	nexussu_set_manager_uid(3001);
	CHECK(nexussu_is_manager(3001), "registered uid should be recognized as manager");
	CHECK(!nexussu_is_manager(3002), "unrelated uid should not be recognized as manager");

	test_set_current_uid(3001);
	CHECK(nexussu_check_manager(), "check_manager should match the registered manager uid");

	/* nexussu_reset_manager() is only supposed to work for uid 0 (root) */
	test_set_current_uid(3001);
	nexussu_reset_manager();
	CHECK(nexussu_is_manager(3001), "reset_manager called as non-root should not clear the manager uid");

	test_set_current_uid(0);
	nexussu_reset_manager();
	CHECK(!nexussu_is_manager(3001), "reset_manager called as root should clear the manager uid");
}

static void test_stealth_check(void) {
	printf("test_stealth_check\n");
	CHECK(nexussu_stealth_check("/system/bin/su"), "a path to su should be flagged");
	CHECK(nexussu_stealth_check("/data/adb/magisk/magisk"), "a path containing magisk should be flagged");
	CHECK(nexussu_stealth_check("com.nexussu.manager"), "the manager's own package name should be flagged");
	CHECK(!nexussu_stealth_check("/system/bin/toolbox"), "an unrelated path should not be flagged");
	CHECK(!nexussu_stealth_check(NULL), "a NULL filename should not crash and should not be flagged");
}

static void test_hide_dir_check(void) {
	printf("test_hide_dir_check\n");
	nexussu_reset_manager(); /* ensure clean state from the previous test (we're root here) */
	test_set_current_uid(5001); /* an ordinary, non-manager caller */
	CHECK(nexussu_hide_dir_check("nexussu", 7), "a 'nexussu' dir entry should be hidden from an ordinary caller");
	CHECK(nexussu_hide_dir_check("magisk", 6), "a 'magisk' dir entry should be hidden from an ordinary caller");
	CHECK(!nexussu_hide_dir_check("Download", 8), "an unrelated dir entry should not be hidden");

	nexussu_set_manager_uid(5001);
	test_set_current_uid(5001);
	CHECK(!nexussu_hide_dir_check("nexussu", 7), "the manager app itself should still see its own directory");
	nexussu_reset_manager();
}

static void test_scrub_utsname(void) {
	printf("test_scrub_utsname\n");
	struct new_utsname name;
	memset(&name, 0, sizeof(name));
	strncpy(name.release, "4.19.113-nexussu-perf+", sizeof(name.release) - 1);
	nexussu_scrub_utsname(&name);
	CHECK(strstr(name.release, "nexussu") == NULL, "scrub_utsname should blank out 'nexussu' in release");

	memset(&name, 0, sizeof(name));
	strncpy(name.release, "4.19.113-stock", sizeof(name.release) - 1);
	char before[65];
	strncpy(before, name.release, sizeof(before));
	nexussu_scrub_utsname(&name);
	CHECK(strcmp(before, name.release) == 0, "scrub_utsname should leave an unrelated release string untouched");
}

static void test_deny_pid_queue(void) {
	printf("test_deny_pid_queue\n");
	nexussu_report_deny_exec(4242);
	int pid = nexussu_wait_for_deny_pid();
	CHECK(pid == 4242, "wait_for_deny_pid should return the pid that was just reported");
}

int main(void) {
	test_trusted_uid_allowlist();
	test_deny_uid_list();
	test_manager_registration();
	test_stealth_check();
	test_hide_dir_check();
	test_scrub_utsname();
	test_deny_pid_queue();

	printf("\n%d/%d checks passed\n", g_checks - g_failures, g_checks);
	if (g_failures > 0) {
		printf("%d FAILURE(S)\n", g_failures);
		return 1;
	}
	printf("ALL PASSED\n");
	return 0;
}

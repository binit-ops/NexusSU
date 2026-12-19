#!/usr/bin/env bash
# Generates a minimal, fake "kernel source tree" with just enough of the
# real files/lines that kernel/apply.sh anchors on, formatted the way a
# real pre-GKI kernel tree actually is (notably: opening braces for
# multi-line function signatures on their own line).
#
# This exists so apply.sh's sed-based patches can be exercised by CI
# without a multi-GB real kernel checkout. It is NOT a buildable kernel --
# none of these files compile -- it only has to contain the exact anchor
# text each apply.sh step greps/inserts around, so that a change to
# apply.sh that breaks an anchor (as has happened before) is caught by
# apply.sh's own verify() failing, instead of silently doing nothing.
#
# Usage: gen_mock_kernel.sh /path/to/output/dir

set -euo pipefail

OUT="${1:?Usage: gen_mock_kernel.sh /path/to/output/dir}"
rm -rf "$OUT"
mkdir -p "$OUT"/{fs/proc,kernel,include/linux,security/selinux}

# --- kernel/Makefile (Step 1) ---
cat > "$OUT/kernel/Makefile" <<'EOF'
obj-y += exit.o fork.o sys.o
EOF

# --- include/linux/sched.h (Step 2) ---
cat > "$OUT/include/linux/sched.h" <<'EOF'
struct task_struct {
	pid_t pid;
	int flags;
};
EOF

# --- kernel/exit.c (Step 3) ---
cat > "$OUT/kernel/exit.c" <<'EOF'
#include <linux/sched.h>

void do_exit(long code)
{
	do_task_dead();
}
EOF

# --- kernel/sys.c (Steps 4, 12, part of 13's target file) ---
cat > "$OUT/kernel/sys.c" <<'EOF'
#include <linux/syscalls.h>

SYSCALL_DEFINE5(prctl, int, option, unsigned long, arg2, unsigned long, arg3,
		unsigned long, arg4, unsigned long, arg5)
{
	long error;
	error = 0;
	return error;
}

SYSCALL_DEFINE1(newuname, struct new_utsname __user *, name)
{
	int errno = 0;
	down_read(&uts_sem);
	errno = copy_to_user(name, utsname(), sizeof(*name));
	up_read(&uts_sem);
	return errno;
}
EOF

# --- fs/exec.c (Step 5) ---
cat > "$OUT/fs/exec.c" <<'EOF'
#include <linux/binfmts.h>

static int exec_binprm(struct linux_binprm *bprm)
{
	int retval;
	retval = prepare_bprm_creds(bprm);
	return retval;
}
EOF

# --- fs/namei.c (Step 6) ---
cat > "$OUT/fs/namei.c" <<'EOF'
#include <linux/namei.h>

static struct dentry *filename_lookup(int dfd, struct filename *name, unsigned flags, struct path *path, struct path *root)
{
	int retval;
	retval = 0;
	return retval;
}
EOF

# --- fs/stat.c (Step 6) ---
cat > "$OUT/fs/stat.c" <<'EOF'
#include <linux/fs.h>

int vfs_getattr_nosec(const struct path *path, struct kstat *stat, u32 request_mask, unsigned int query_flags)
{
	stat->mode = 0;
	return 0;
}
EOF

# --- fs/namespace.c (Step 7) ---
cat > "$OUT/fs/namespace.c" <<'EOF'
#include <linux/mount.h>

static int show_mountinfo(struct seq_file *m, struct vfsmount *mnt)
{
	seq_puts(m, "");
	return 0;
}
EOF

# --- fs/proc/task_mmu.c (Step 7) ---
cat > "$OUT/fs/proc/task_mmu.c" <<'EOF'
#include <linux/mm.h>

static int m_show(struct seq_file *m, void *v)
{
	struct vm_area_struct *vma = v;
	show_map_vma(m, vma);
	return 0;
}
EOF

# --- security/selinux/avc.c (Step 8) ---
cat > "$OUT/security/selinux/avc.c" <<'EOF'
int avc_has_perm(u32 ssid, u32 tsid, u16 tclass, u32 requested, struct common_audit_data *auditdata)
{
	int rc;
	rc = 0;
	return rc;
}

int avc_has_extended_perms(u32 ssid, u32 tsid, u16 tclass, u32 requested, u8 driver, u8 perm, struct common_audit_data *ad)
{
	int rc;
	rc = 0;
	return rc;
}
EOF

# --- security/selinux/hooks.c (Step 9) ---
cat > "$OUT/security/selinux/hooks.c" <<'EOF'
#include <linux/selinux.h>

static int selinux_getprocattr(struct task_struct *p, char *name, char **value)
{
	int error;
	error = 0;
	return error;
}
EOF

# --- security/selinux/selinuxfs.c (Steps 10, 13) ---
cat > "$OUT/security/selinux/selinuxfs.c" <<'EOF'
static ssize_t sel_read_enforce(struct file *file, char __user *buf,
			 size_t count, loff_t *ppos)
{
	char tmpbuf[TMPBUFLEN];
	ssize_t length;
	length = scnprintf(tmpbuf, TMPBUFLEN, "%d", enforcing_enabled);
	return length;
}

static ssize_t sel_write_enforce(struct file *file, const char __user *buf,
			  size_t count, loff_t *ppos)
{
	char *page = NULL;
	ssize_t length;
	length = count;
	return length;
}
EOF

# --- fs/readdir.c (Step 11) ---
cat > "$OUT/fs/readdir.c" <<'EOF'
#include <linux/fs.h>

static int filldir64(struct dir_context *ctx, const char *name, int namlen,
		      loff_t offset, u64 ino, unsigned int d_type)
{
	int reclen;
	reclen = 0;
	return reclen;
}
EOF

echo "[*] Mock kernel tree generated at $OUT"

#!/bin/bash
# NexusSU Professional Kernel Patcher
set -e

KERNEL_DIR=$1
if [ -z "$KERNEL_DIR" ]; then echo "Usage: ./apply.sh /path/to/kernel/source"; exit 1; fi
if [ ! -d "$KERNEL_DIR/fs" ]; then echo "Error: Invalid kernel tree."; exit 1; fi

# backup FILE: saves a pristine copy the first time a given file is touched,
# so a bad run can be undone with `cp file.nexussu.orig file` instead of
# re-cloning the whole kernel tree. Never overwrites an existing backup, so
# re-running apply.sh after a partial/failed patch still backs up from the
# true original, not from an already-patched state.
backup() {
	local f="$1"
	if [ ! -f "$f.nexussu.orig" ]; then
		cp "$f" "$f.nexussu.orig"
	fi
}

# verify FILE MARKER STEP: confirms the hook text we just tried to insert is
# actually present in the file. `sed -i '/pattern/a\...'` exits 0 even when
# "pattern" never matched anything in the file -- it just silently does
# nothing -- which is exactly how several real bugs in this script went
# unnoticed for a while: the step printed as if it succeeded, and the miss
# only showed up much later as a kernel compile error (or not at all). This
# turns that silent no-op into an immediate, specific failure.
verify() {
	local file="$1"
	local marker="$2"
	local step="$3"
	if ! grep -qF -- "$marker" "$file"; then
		echo "[-] FAILED: $step"
		echo "    Expected to find this text in $file after patching, but didn't:"
		echo "        $marker"
		echo "    This usually means this kernel tree's source doesn't match the exact"
		echo "    line(s) this script anchors on (common across kernel versions/vendors)."
		echo "    See docs/hooks.html for the manual-patching guide, or diff"
		echo "    $file against $file.nexussu.orig to see what (if anything) changed."
		exit 1
	fi
}

echo "[*] Applying NexusSU Professional Hooks to $KERNEL_DIR..."

# Step 1: Add Core Engine Files
echo "[*] Step 1: Copying core files..."
backup "$KERNEL_DIR/kernel/Makefile"
cp include_linux_nexussu.h $KERNEL_DIR/include/linux/nexussu.h
cp kernel_nexussu_state.c $KERNEL_DIR/kernel/nexussu_state.c
echo 'obj-y += nexussu_state.o' >> $KERNEL_DIR/kernel/Makefile
verify "$KERNEL_DIR/include/linux/nexussu.h" "nexussu_escalate" "Step 1 (copy include_linux_nexussu.h)"
verify "$KERNEL_DIR/kernel/nexussu_state.c" "nexussu_add_trusted_uid" "Step 1 (copy kernel_nexussu_state.c)"
verify "$KERNEL_DIR/kernel/Makefile" "nexussu_state.o" "Step 1 (kernel/Makefile)"

# Step 2: Task Tracking Flag (Zero KABI Breakage)
# nexussu_escalate() marks the CURRENT task as granted; this field is what
# avc.c/hooks.c check afterwards, since by then the task's uid is already 0
# and the UID allowlist no longer identifies it.
echo "[*] Step 2: Patching include/linux/sched.h (task tracking flag)..."
backup "$KERNEL_DIR/include/linux/sched.h"
sed -i '/^\tpid_t pid;/a\	bool nexussu_granted;' $KERNEL_DIR/include/linux/sched.h
verify "$KERNEL_DIR/include/linux/sched.h" "bool nexussu_granted;" "Step 2 (include/linux/sched.h)"

# Step 3: Non-Intrusive Task Tracking (Process cleanup)
# Kernel style puts the opening brace on its own line, so the hook is
# inserted after the function signature AND the brace line (the `N`
# commands below pull each following line into the match before appending).
echo "[*] Step 3: Patching kernel/exit.c (Process cleanup)..."
backup "$KERNEL_DIR/kernel/exit.c"
sed -i '/void do_exit(long code)/{
N
a\
	current->nexussu_granted = false;
}' $KERNEL_DIR/kernel/exit.c
verify "$KERNEL_DIR/kernel/exit.c" "current->nexussu_granted = false;" "Step 3 (kernel/exit.c)"

# Step 4: prctl Syscall Hook & Namespace Safety
echo "[*] Step 4: Patching kernel/sys.c (prctl hook)..."
backup "$KERNEL_DIR/kernel/sys.c"
sed -i '/^SYSCALL_DEFINE5(prctl, int, option, unsigned long, arg2, unsigned long, arg3,/{
N
N
a\
	if (option == 0x4E535553) { uid_t caller_uid = from_kuid(&init_user_ns, current_uid()); if (!uid_eq(current_uid(), GLOBAL_ROOT_UID)) { if (arg2 == 5) { if (!nexussu_check_manager()) { nexussu_set_manager_uid(caller_uid); return 0; } return -EPERM; } if (!nexussu_is_manager(caller_uid)) return -EPERM; } switch (arg2) { case 1: nexussu_add_trusted_uid((uid_t)arg3); return 0; case 2: nexussu_revoke_trusted_uid((uid_t)arg3); return 0; case 3: nexussu_escalate(); return 0; case 4: return 100; case 6: nexussu_add_deny_uid((uid_t)arg3); return 0; case 7: nexussu_remove_deny_uid((uid_t)arg3); return 0; case 8: return nexussu_wait_for_deny_pid(); case 9: return nexussu_check_manager(); case 10: nexussu_reset_manager(); return 0; default: return -EINVAL; } }
}' $KERNEL_DIR/kernel/sys.c
verify "$KERNEL_DIR/kernel/sys.c" "nexussu_add_trusted_uid((uid_t)arg3)" "Step 4 (kernel/sys.c prctl hook)"
sed -i '/#include <linux\/syscalls.h>/a #include <linux/nexussu.h>' $KERNEL_DIR/kernel/sys.c
verify "$KERNEL_DIR/kernel/sys.c" "#include <linux/nexussu.h>" "Step 4 (kernel/sys.c include)"

# Step 5: Execution Interception & Denylist Reporting
# nexussu_is_granted() checks the UID allowlist here, BEFORE creds are
# swapped, so this is the only call site that uses the UID-based check.
# This anchor is a statement inside the function body (brace already open),
# so no `N` is needed.
echo "[*] Step 5: Patching fs/exec.c..."
backup "$KERNEL_DIR/fs/exec.c"
sed -i '/retval = prepare_bprm_creds(bprm);/a\	if (nexussu_is_denied(current_uid())) { if (nexussu_stealth_check(bprm->filename)) return -EACCES; nexussu_report_deny_exec(current->pid); } if (nexussu_is_granted(current_uid())) { nexussu_escalate(); }' $KERNEL_DIR/fs/exec.c
verify "$KERNEL_DIR/fs/exec.c" "nexussu_is_granted(current_uid())" "Step 5 (fs/exec.c)"
sed -i '/#include <linux\/binfmts.h>/a #include <linux/nexussu.h>' $KERNEL_DIR/fs/exec.c
verify "$KERNEL_DIR/fs/exec.c" "#include <linux/nexussu.h>" "Step 5 (fs/exec.c include)"

# Step 6: Low-Level VFS Stealth Resolution
echo "[*] Step 6: Patching fs/namei.c and fs/stat.c..."
backup "$KERNEL_DIR/fs/namei.c"
backup "$KERNEL_DIR/fs/stat.c"
sed -i '/static struct dentry \*filename_lookup(int dfd, struct filename \*name, unsigned flags, struct path \*path, struct path \*root)/{
N
a\
	if (name && nexussu_stealth_check(name->name)) return -ENOENT;
}' $KERNEL_DIR/fs/namei.c
verify "$KERNEL_DIR/fs/namei.c" "nexussu_stealth_check(name->name)" "Step 6 (fs/namei.c)"
sed -i '/#include <linux\/namei.h>/a #include <linux/nexussu.h>' $KERNEL_DIR/fs/namei.c
verify "$KERNEL_DIR/fs/namei.c" "#include <linux/nexussu.h>" "Step 6 (fs/namei.c include)"
sed -i '/int vfs_getattr_nosec(const struct path \*path, struct kstat \*stat, u32 request_mask, unsigned int query_flags)/{
N
a\
	if (path && path->dentry && nexussu_stealth_check(path->dentry->d_name.name)) return -ENOENT;
}' $KERNEL_DIR/fs/stat.c
verify "$KERNEL_DIR/fs/stat.c" "nexussu_stealth_check(path->dentry->d_name.name)" "Step 6 (fs/stat.c)"
sed -i '/#include <linux\/fs.h>/a #include <linux/nexussu.h>' $KERNEL_DIR/fs/stat.c
verify "$KERNEL_DIR/fs/stat.c" "#include <linux/nexussu.h>" "Step 6 (fs/stat.c include)"

# Step 7: Targeted Procfs Filtering (Zero I/O Penalty)
echo "[*] Step 7: Patching fs/namespace.c and fs/proc/task_mmu.c..."
backup "$KERNEL_DIR/fs/namespace.c"
backup "$KERNEL_DIR/fs/proc/task_mmu.c"
sed -i '/static int show_mountinfo(struct seq_file \*m, struct vfsmount \*mnt)/{
N
a\
	if (mnt && mnt->mnt_devname && nexussu_stealth_check(mnt->mnt_devname)) return 0;
}' $KERNEL_DIR/fs/namespace.c
verify "$KERNEL_DIR/fs/namespace.c" "nexussu_stealth_check(mnt->mnt_devname)" "Step 7 (fs/namespace.c)"
sed -i '/#include <linux\/mount.h>/a #include <linux/nexussu.h>' $KERNEL_DIR/fs/namespace.c
verify "$KERNEL_DIR/fs/namespace.c" "#include <linux/nexussu.h>" "Step 7 (fs/namespace.c include)"
sed -i '/static int m_show(struct seq_file \*m, void \*v)/{
N
a\
	if (vma && vma->vm_file && nexussu_stealth_check(vma->vm_file->f_path.dentry->d_name.name)) return 0;
}' $KERNEL_DIR/fs/proc/task_mmu.c
verify "$KERNEL_DIR/fs/proc/task_mmu.c" "nexussu_stealth_check(vma->vm_file->f_path.dentry->d_name.name)" "Step 7 (fs/proc/task_mmu.c)"
sed -i '/#include <linux\/mm.h>/a #include <linux/nexussu.h>' $KERNEL_DIR/fs/proc/task_mmu.c
verify "$KERNEL_DIR/fs/proc/task_mmu.c" "#include <linux/nexussu.h>" "Step 7 (fs/proc/task_mmu.c include)"

# Step 8: Dynamic SELinux Bypass
# These run for the lifetime of an already-escalated task (creds are already
# root by this point), so they check the per-task flag, not the UID allowlist.
echo "[*] Step 8: Patching security/selinux/avc.c..."
backup "$KERNEL_DIR/security/selinux/avc.c"
sed -i '/int avc_has_perm(u32 ssid, u32 tsid, u16 tclass, u32 requested, struct common_audit_data \*auditdata)/{
N
a\
	if (current->nexussu_granted) return 0;
}' $KERNEL_DIR/security/selinux/avc.c
sed -i '/int avc_has_extended_perms(u32 ssid, u32 tsid, u16 tclass, u32 requested, u8 driver, u8 perm, struct common_audit_data \*ad)/{
N
a\
	if (current->nexussu_granted) return 0;
}' $KERNEL_DIR/security/selinux/avc.c
if [ "$(grep -cF 'if (current->nexussu_granted) return 0;' $KERNEL_DIR/security/selinux/avc.c)" -lt 2 ]; then
	echo "[-] FAILED: Step 8 (security/selinux/avc.c)"
	echo "    Expected two 'if (current->nexussu_granted) return 0;' hooks (avc_has_perm"
	echo "    and avc_has_extended_perms) but found fewer. See docs/hooks.html, or diff"
	echo "    against security/selinux/avc.c.nexussu.orig."
	exit 1
fi

# Step 9: SELinux Context Spoof
echo "[*] Step 9: Patching security/selinux/hooks.c..."
backup "$KERNEL_DIR/security/selinux/hooks.c"
sed -i '/static int selinux_getprocattr(struct task_struct \*p, char \*name, char \*\*value)/{
N
a\
	if (p->nexussu_granted && strcmp(name, "current") == 0) { *value = kstrdup("u:r:su:s0", GFP_KERNEL); if (*value == NULL) return -ENOMEM; return strlen("u:r:su:s0"); }
}' $KERNEL_DIR/security/selinux/hooks.c
verify "$KERNEL_DIR/security/selinux/hooks.c" "p->nexussu_granted && strcmp(name, \"current\") == 0" "Step 9 (security/selinux/hooks.c)"
sed -i '/#include <linux\/selinux.h>/a #include <linux/slab.h>\n#include <linux\/string.h>' $KERNEL_DIR/security/selinux/hooks.c
verify "$KERNEL_DIR/security/selinux/hooks.c" "#include <linux/slab.h>" "Step 9 (security/selinux/hooks.c includes)"

# Step 10: SELinux Enforce Stealth
echo "[*] Step 10: Patching security/selinux/selinuxfs.c..."
backup "$KERNEL_DIR/security/selinux/selinuxfs.c"
sed -i 's/length = scnprintf(tmpbuf, TMPBUFLEN, "%d", enforcing_enabled);/length = scnprintf(tmpbuf, TMPBUFLEN, "%d", 1);/' $KERNEL_DIR/security/selinux/selinuxfs.c
verify "$KERNEL_DIR/security/selinux/selinuxfs.c" 'scnprintf(tmpbuf, TMPBUFLEN, "%d", 1);' "Step 10 (security/selinux/selinuxfs.c enforce stealth)"

# Step 11: Advanced Directory Stealth
echo "[*] Step 11: Patching fs/readdir.c..."
backup "$KERNEL_DIR/fs/readdir.c"
sed -i '/#include <linux\/fs.h>/a #include <linux/nexussu.h>' $KERNEL_DIR/fs/readdir.c
verify "$KERNEL_DIR/fs/readdir.c" "#include <linux/nexussu.h>" "Step 11 (fs/readdir.c include)"
sed -i '/static int filldir64(struct dir_context \*ctx, const char \*name, int namlen,/{
N
N
a\
	if (nexussu_hide_dir_check(name, namlen)) return 0;
}' $KERNEL_DIR/fs/readdir.c
verify "$KERNEL_DIR/fs/readdir.c" "nexussu_hide_dir_check(name, namlen)" "Step 11 (fs/readdir.c filldir64 hook)"

# Step 12: UTSname Stealth
echo "[*] Step 12: Patching kernel/sys.c (uname scrubbing)..."
sed -i '/SYSCALL_DEFINE1(newuname, struct new_utsname __user \*, name)/,/^}/ s/return errno;/if (errno == 0) { nexussu_scrub_utsname(name); } return errno;/' $KERNEL_DIR/kernel/sys.c
verify "$KERNEL_DIR/kernel/sys.c" "nexussu_scrub_utsname(name)" "Step 12 (kernel/sys.c uname scrubbing)"

# Step 13: SELinux Write Protection
echo "[*] Step 13: Patching security/selinux/selinuxfs.c (Block SELinux disabling)..."
sed -i '/static ssize_t sel_write_enforce(struct file \*file, const char __user \*buf,/{
N
N
a\
	uid_t caller_uid = from_kuid(&init_user_ns, current_uid()); if (!nexussu_is_manager(caller_uid)) return -EACCES;
}' $KERNEL_DIR/security/selinux/selinuxfs.c
verify "$KERNEL_DIR/security/selinux/selinuxfs.c" "if (!nexussu_is_manager(caller_uid)) return -EACCES;" "Step 13 (security/selinux/selinuxfs.c write protection)"

echo "[+] NexusSU Professional Hooks applied successfully!"
echo "[i] Pristine copies of every file this script touched were saved alongside"
echo "    them as <file>.nexussu.orig -- restore one with 'cp <file>.nexussu.orig <file>'."

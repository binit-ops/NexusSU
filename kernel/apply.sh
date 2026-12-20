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
#
# NOTE: only use this for markers that are specific to OUR hook text (a
# nexussu_* symbol, say). Verifying a plain stdlib/kernel header include
# line is NOT reliable this way -- that exact line can already exist in the
# file before we ever touch it (several of the "#include <linux/...>" steps
# below turned out to already be present in a real 5.4 vendor tree), so a
# verify() against it would silently report success even on a run that
# changed nothing.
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

# insert_in_body FILE ANCHOR_REGEX HOOK_LINE: inserts HOOK_LINE as the first
# statement of the function whose signature matches ANCHOR_REGEX.
#
# Earlier versions of this script counted a fixed number of lines (sed's
# `N` command) between the anchor and the function's opening brace, on the
# assumption that a given function's signature always wraps onto the same
# number of lines. Real kernels don't cooperate: the exact same function can
# have its signature on one line in one kernel version, wrapped across two
# or three lines (with the wrap point in a different place) in another, or
# with a stray blank line before the brace in a vendor tree. A fixed line
# count silently lands the hook in the wrong place -- sometimes still valid
# C by accident, sometimes not -- the moment that assumption is wrong.
#
# Instead, this scans forward from the anchor to the first line that is
# JUST "{" by itself, which is where kernel coding style always puts a
# function's opening brace (including for a multi-line signature), and
# inserts right after THAT line -- regardless of how many lines the
# signature itself took to get there.
insert_in_body() {
	local file="$1"
	local anchor="$2"
	local hook="$3"
	sed -i "/$anchor/,/^{\$/{ /^{\$/a\\
	$hook
}" "$file"
}

# ensure_include FILE HEADER_LINE AFTER_ANCHOR: adds HEADER_LINE (e.g.
# "#include <linux/nexussu.h>") right after the first line matching
# AFTER_ANCHOR, unless HEADER_LINE is already present in the file (several
# of the headers these hooks need -- slab.h, string.h -- turned out to
# already be included by some real kernel trees).
ensure_include() {
	local file="$1"
	local header="$2"
	local after_anchor="$3"
	if ! grep -qF -- "$header" "$file"; then
		sed -i "/$after_anchor/a $header" "$file"
	fi
}

# insert_before_final_return FILE ANCHOR HOOK_LINE: inserts HOOK_LINE right
# before the last statement of the function whose signature contains the
# literal substring ANCHOR, i.e. immediately above the line that precedes
# the function's closing "}".
#
# Step 12 (uname scrubbing) originally assumed every kernel's newuname()
# funnels every return path through one shared "return errno;" at the end
# (true of the synthetic mock tree this script was first written against).
# Real kernels don't do that -- this tree's newuname() bails out early with
# explicit "return -EFAULT;" statements and only reaches a final, bare
# "return 0;" once every earlier check has already passed. By the time
# control reaches a function's LAST statement, every other return in the
# body has necessarily already happened, so inserting right before it is
# correct and unconditional regardless of which of those two shapes (or any
# other) the function happens to use -- there's no need to pattern-match the
# exact text of the final return statement at all.
insert_before_final_return() {
	local file="$1"
	local anchor="$2"
	local hook="$3"
	awk -v anchor="$anchor" -v hook="$hook" '
	{ lines[NR] = $0 }
	END {
		astart = 0
		for (i = 1; i <= NR; i++) {
			if (index(lines[i], anchor) > 0) { astart = i; break }
		}
		if (astart == 0) { print "__NEXUSSU_ANCHOR_NOT_FOUND__" > "/dev/stderr"; exit 1 }
		bstart = 0
		for (i = astart; i <= NR; i++) {
			if (lines[i] == "{") { bstart = i; break }
		}
		if (bstart == 0) { print "__NEXUSSU_BRACE_NOT_FOUND__" > "/dev/stderr"; exit 1 }
		bend = 0
		for (i = bstart + 1; i <= NR; i++) {
			if (lines[i] == "}") { bend = i; break }
		}
		if (bend == 0) { print "__NEXUSSU_END_NOT_FOUND__" > "/dev/stderr"; exit 1 }
		lastline = 0
		for (i = bend - 1; i >= bstart; i--) {
			if (lines[i] !~ /^[ \t]*$/) { lastline = i; break }
		}
		if (lastline == 0) { print "__NEXUSSU_LAST_STMT_NOT_FOUND__" > "/dev/stderr"; exit 1 }
		for (i = 1; i <= NR; i++) {
			if (i == lastline) {
				line = lines[i]
				match(line, /^[ \t]*/)
				indent = substr(line, RSTART, RLENGTH)
				print indent hook
			}
			print lines[i]
		}
	}' "$file" > "$file.nexussu.tmp" && mv "$file.nexussu.tmp" "$file"
}

# resolve_file ANCHOR FILE...: prints the first FILE (of the given
# candidates) that actually contains ANCHOR, or nothing if none do. Used
# where a function has moved to a different file across kernel versions
# (show_mountinfo moved from fs/namespace.c to fs/proc_namespace.c in a
# mainline refactor well before the 5.4 vendor tree this was tested
# against).
resolve_file() {
	local anchor="$1"; shift
	local f
	for f in "$@"; do
		if [ -f "$f" ] && grep -qF -- "$anchor" "$f"; then
			echo "$f"
			return 0
		fi
	done
	return 1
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
#
# The field this anchors on is tab-aligned in some kernels ("pid_t\t\t\tpid;")
# and single-space-separated in others ("pid_t pid;") -- [[:space:]]\+
# matches either.
echo "[*] Step 2: Patching include/linux/sched.h (task tracking flag)..."
backup "$KERNEL_DIR/include/linux/sched.h"
sed -i '/^\tpid_t[[:space:]]\+pid;/a\	bool nexussu_granted;' $KERNEL_DIR/include/linux/sched.h
verify "$KERNEL_DIR/include/linux/sched.h" "bool nexussu_granted;" "Step 2 (include/linux/sched.h)"

# Step 3: Non-Intrusive Task Tracking (Process cleanup)
# Anchored on "do_exit(long code)" rather than "void do_exit(long code)" --
# some kernels declare it "void __noreturn do_exit(long code)", and the
# attribute in between breaks a literal "void do_exit" match.
echo "[*] Step 3: Patching kernel/exit.c (Process cleanup)..."
backup "$KERNEL_DIR/kernel/exit.c"
insert_in_body "$KERNEL_DIR/kernel/exit.c" 'do_exit(long code)' 'current->nexussu_granted = false;'
verify "$KERNEL_DIR/kernel/exit.c" "current->nexussu_granted = false;" "Step 3 (kernel/exit.c)"

# Step 4: prctl Syscall Hook & Namespace Safety
echo "[*] Step 4: Patching kernel/sys.c (prctl hook)..."
backup "$KERNEL_DIR/kernel/sys.c"
insert_in_body "$KERNEL_DIR/kernel/sys.c" '^SYSCALL_DEFINE5(prctl, int, option, unsigned long, arg2, unsigned long, arg3,' \
	'if (option == 0x4E535553) { uid_t caller_uid = from_kuid(\&init_user_ns, current_uid()); if (!uid_eq(current_uid(), GLOBAL_ROOT_UID)) { if (arg2 == 5) { if (!nexussu_check_manager()) { nexussu_set_manager_uid(caller_uid); return 0; } return -EPERM; } if (!nexussu_is_manager(caller_uid)) return -EPERM; } switch (arg2) { case 1: nexussu_add_trusted_uid((uid_t)arg3); return 0; case 2: nexussu_revoke_trusted_uid((uid_t)arg3); return 0; case 3: nexussu_escalate(); return 0; case 4: return 100; case 6: nexussu_add_deny_uid((uid_t)arg3); return 0; case 7: nexussu_remove_deny_uid((uid_t)arg3); return 0; case 8: return nexussu_wait_for_deny_pid(); case 9: return nexussu_check_manager(); case 10: nexussu_reset_manager(); return 0; default: return -EINVAL; } }'
verify "$KERNEL_DIR/kernel/sys.c" "nexussu_add_trusted_uid((uid_t)arg3)" "Step 4 (kernel/sys.c prctl hook)"
ensure_include "$KERNEL_DIR/kernel/sys.c" '#include <linux/nexussu.h>' '#include <linux\/syscalls.h>'
verify "$KERNEL_DIR/kernel/sys.c" "#include <linux/nexussu.h>" "Step 4 (kernel/sys.c include)"

# Step 5: Execution Interception & Denylist Reporting
# nexussu_is_granted() checks the UID allowlist here, BEFORE creds are
# swapped, so this is the only call site that uses the UID-based check.
# This anchor is a statement inside the function body (brace already open),
# so it's a plain append, not insert_in_body.
echo "[*] Step 5: Patching fs/exec.c..."
backup "$KERNEL_DIR/fs/exec.c"
sed -i '/retval = prepare_bprm_creds(bprm);/a\	if (nexussu_is_denied(current_uid())) { if (nexussu_stealth_check(bprm->filename)) return -EACCES; nexussu_report_deny_exec(current->pid); } if (nexussu_is_granted(current_uid())) { nexussu_escalate(); }' $KERNEL_DIR/fs/exec.c
verify "$KERNEL_DIR/fs/exec.c" "nexussu_is_granted(current_uid())" "Step 5 (fs/exec.c)"
ensure_include "$KERNEL_DIR/fs/exec.c" '#include <linux/nexussu.h>' '#include <linux\/binfmts.h>'
verify "$KERNEL_DIR/fs/exec.c" "#include <linux/nexussu.h>" "Step 5 (fs/exec.c include)"

# Step 6: Low-Level VFS Stealth Resolution
# filename_lookup()'s return type (int vs struct dentry *) and "static"-ness
# vary across kernel versions; its parameter list doesn't, so the anchor
# below only matches on that stable part.
echo "[*] Step 6: Patching fs/namei.c and fs/stat.c..."
backup "$KERNEL_DIR/fs/namei.c"
backup "$KERNEL_DIR/fs/stat.c"
insert_in_body "$KERNEL_DIR/fs/namei.c" 'filename_lookup(int dfd, struct filename \*name, unsigned flags,' \
	'if (name \&\& nexussu_stealth_check(name->name)) return -ENOENT;'
verify "$KERNEL_DIR/fs/namei.c" "nexussu_stealth_check(name->name)" "Step 6 (fs/namei.c)"
ensure_include "$KERNEL_DIR/fs/namei.c" '#include <linux/nexussu.h>' '#include <linux\/namei.h>'
verify "$KERNEL_DIR/fs/namei.c" "#include <linux/nexussu.h>" "Step 6 (fs/namei.c include)"
insert_in_body "$KERNEL_DIR/fs/stat.c" 'vfs_getattr_nosec(const struct path \*path, struct kstat \*stat,' \
	'if (path \&\& path->dentry \&\& nexussu_stealth_check(path->dentry->d_name.name)) return -ENOENT;'
verify "$KERNEL_DIR/fs/stat.c" "nexussu_stealth_check(path->dentry->d_name.name)" "Step 6 (fs/stat.c)"
ensure_include "$KERNEL_DIR/fs/stat.c" '#include <linux/nexussu.h>' '#include <linux\/fs.h>'
verify "$KERNEL_DIR/fs/stat.c" "#include <linux/nexussu.h>" "Step 6 (fs/stat.c include)"

# Step 7: Targeted Procfs Filtering (Zero I/O Penalty)
# show_mountinfo() moved from fs/namespace.c to fs/proc_namespace.c in a
# mainline refactor (resolve_file picks whichever one actually has it).
# task_mmu.c's per-VMA renderer was called m_show() in older kernels and is
# show_map_vma() in newer ones -- same two parameters, just renamed -- so
# this tries both anchors in turn.
echo "[*] Step 7: Patching fs/namespace.c/fs/proc_namespace.c and fs/proc/task_mmu.c..."
MOUNTINFO_SIG='static int show_mountinfo(struct seq_file *m, struct vfsmount *mnt)'
MOUNTINFO_FILE=$(resolve_file "$MOUNTINFO_SIG" "$KERNEL_DIR/fs/proc_namespace.c" "$KERNEL_DIR/fs/namespace.c") || true
if [ -z "$MOUNTINFO_FILE" ]; then
	echo "[-] FAILED: Step 7 (show_mountinfo not found in fs/proc_namespace.c or fs/namespace.c)"
	echo "    See docs/hooks.html for the manual-patching guide."
	exit 1
fi
backup "$MOUNTINFO_FILE"
insert_in_body "$MOUNTINFO_FILE" 'static int show_mountinfo(struct seq_file \*m, struct vfsmount \*mnt)' \
	'if (mnt \&\& mnt->mnt_devname \&\& nexussu_stealth_check(mnt->mnt_devname)) return 0;'
verify "$MOUNTINFO_FILE" "nexussu_stealth_check(mnt->mnt_devname)" "Step 7 ($MOUNTINFO_FILE)"
if grep -qF '#include <linux/mount.h>' "$MOUNTINFO_FILE"; then
	ensure_include "$MOUNTINFO_FILE" '#include <linux/nexussu.h>' '#include <linux\/mount.h>'
else
	# fs/proc_namespace.c doesn't include linux/mount.h directly; anchor on
	# its own local internal.h include instead.
	ensure_include "$MOUNTINFO_FILE" '#include <linux/nexussu.h>' '#include "internal.h"'
fi
verify "$MOUNTINFO_FILE" "#include <linux/nexussu.h>" "Step 7 ($MOUNTINFO_FILE include)"

backup "$KERNEL_DIR/fs/proc/task_mmu.c"
if grep -q '^static int m_show(struct seq_file \*m, void \*v)' "$KERNEL_DIR/fs/proc/task_mmu.c"; then
	TASKMMU_ANCHOR='static int m_show(struct seq_file \*m, void \*v)'
elif grep -q '^show_map_vma(struct seq_file \*m, struct vm_area_struct \*vma)' "$KERNEL_DIR/fs/proc/task_mmu.c"; then
	TASKMMU_ANCHOR='show_map_vma(struct seq_file \*m, struct vm_area_struct \*vma)'
else
	echo "[-] FAILED: Step 7 (fs/proc/task_mmu.c: neither m_show() nor show_map_vma() found)"
	echo "    See docs/hooks.html for the manual-patching guide."
	exit 1
fi
insert_in_body "$KERNEL_DIR/fs/proc/task_mmu.c" "$TASKMMU_ANCHOR" \
	'if (vma \&\& vma->vm_file \&\& nexussu_stealth_check(vma->vm_file->f_path.dentry->d_name.name)) return 0;'
verify "$KERNEL_DIR/fs/proc/task_mmu.c" "nexussu_stealth_check(vma->vm_file->f_path.dentry->d_name.name)" "Step 7 (fs/proc/task_mmu.c)"
# Not every kernel's task_mmu.c includes linux/mount.h directly (this tree's
# mock kernel doesn't; a real 5.4 vendor tree does) -- fall back to the
# always-present linux/mm.h include when mount.h isn't there.
if grep -qF '#include <linux/mount.h>' "$KERNEL_DIR/fs/proc/task_mmu.c"; then
	ensure_include "$KERNEL_DIR/fs/proc/task_mmu.c" '#include <linux/nexussu.h>' '#include <linux\/mount.h>'
else
	ensure_include "$KERNEL_DIR/fs/proc/task_mmu.c" '#include <linux/nexussu.h>' '#include <linux\/mm.h>'
fi
verify "$KERNEL_DIR/fs/proc/task_mmu.c" "#include <linux/nexussu.h>" "Step 7 (fs/proc/task_mmu.c include)"

# Step 8: Dynamic SELinux Bypass
# These run for the lifetime of an already-escalated task (creds are already
# root by this point), so they check the per-task flag, not the UID allowlist.
# Both functions gained a leading "struct selinux_state *state" parameter in
# newer kernels (SELinux namespacing); anchoring on just the function name
# (not the full old parameter list) matches both, and insert_in_body handles
# however many lines the now-longer signature wraps across.
echo "[*] Step 8: Patching security/selinux/avc.c..."
backup "$KERNEL_DIR/security/selinux/avc.c"
insert_in_body "$KERNEL_DIR/security/selinux/avc.c" '^int avc_has_perm(' 'if (current->nexussu_granted) return 0;'
insert_in_body "$KERNEL_DIR/security/selinux/avc.c" '^int avc_has_extended_perms(' 'if (current->nexussu_granted) return 0;'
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
insert_in_body "$KERNEL_DIR/security/selinux/hooks.c" 'static int selinux_getprocattr(struct task_struct \*p,' \
	'if (p->nexussu_granted \&\& strcmp(name, "current") == 0) { *value = kstrdup("u:r:su:s0", GFP_KERNEL); if (*value == NULL) return -ENOMEM; return strlen("u:r:su:s0"); }'
verify "$KERNEL_DIR/security/selinux/hooks.c" "p->nexussu_granted && strcmp(name, \"current\") == 0" "Step 9 (security/selinux/hooks.c)"
# slab.h/string.h are already included by some kernels' hooks.c; only add
# what's actually missing, anchored on linux/init.h which every variant of
# this file includes first.
ensure_include "$KERNEL_DIR/security/selinux/hooks.c" '#include <linux/slab.h>' '#include <linux\/init.h>'
ensure_include "$KERNEL_DIR/security/selinux/hooks.c" '#include <linux/string.h>' '#include <linux\/init.h>'

# Step 10: SELinux Enforce Stealth
# Older kernels expose a bare "enforcing_enabled" global; newer ones (SELinux
# namespacing) call "enforcing_enabled(state)" instead, often on its own
# wrapped continuation line. Both forms are handled, each anchored specific
# enough not to touch the (unrelated) other call sites of the same function
# elsewhere in this file.
echo "[*] Step 10: Patching security/selinux/selinuxfs.c..."
backup "$KERNEL_DIR/security/selinux/selinuxfs.c"
if grep -qE 'scnprintf\(tmpbuf, TMPBUFLEN, "%d", enforcing_enabled\);' "$KERNEL_DIR/security/selinux/selinuxfs.c"; then
	sed -i 's/scnprintf(tmpbuf, TMPBUFLEN, "%d", enforcing_enabled);/scnprintf(tmpbuf, TMPBUFLEN, "%d", 1);/' "$KERNEL_DIR/security/selinux/selinuxfs.c"
elif grep -qE 'enforcing_enabled\([a-zA-Z0-9_>.-]*\)\);' "$KERNEL_DIR/security/selinux/selinuxfs.c"; then
	sed -i -E 's/enforcing_enabled\([a-zA-Z0-9_>.-]*\)\);/1);/' "$KERNEL_DIR/security/selinux/selinuxfs.c"
else
	echo "[-] FAILED: Step 10 (security/selinux/selinuxfs.c: sel_read_enforce's enforcing_enabled reference not found in either known form)"
	echo "    See docs/hooks.html for the manual-patching guide."
	exit 1
fi
if grep -qF 'scnprintf(tmpbuf, TMPBUFLEN, "%d", enforcing_enabled' "$KERNEL_DIR/security/selinux/selinuxfs.c"; then
	echo "[-] FAILED: Step 10 (security/selinux/selinuxfs.c: enforcing_enabled reference still present after patching)"
	exit 1
fi

# Step 11: Advanced Directory Stealth
echo "[*] Step 11: Patching fs/readdir.c..."
backup "$KERNEL_DIR/fs/readdir.c"
ensure_include "$KERNEL_DIR/fs/readdir.c" '#include <linux/nexussu.h>' '#include <linux\/fs.h>'
verify "$KERNEL_DIR/fs/readdir.c" "#include <linux/nexussu.h>" "Step 11 (fs/readdir.c include)"
insert_in_body "$KERNEL_DIR/fs/readdir.c" 'filldir64(struct dir_context \*ctx, const char \*name, int namlen,' \
	'if (nexussu_hide_dir_check(name, namlen)) return 0;'
verify "$KERNEL_DIR/fs/readdir.c" "nexussu_hide_dir_check(name, namlen)" "Step 11 (fs/readdir.c filldir64 hook)"

# Step 12: UTSname Stealth
# See insert_before_final_return's comment above: real kernels reach
# newuname()'s last statement only once every earlier error return has
# already happened, so the scrub call goes right before whatever that last
# statement actually is (a bare "return 0;" here) rather than pattern-
# matching a specific combined "return errno;" shared by every return path,
# which is a synthetic-mock-only assumption.
echo "[*] Step 12: Patching kernel/sys.c (uname scrubbing)..."
backup "$KERNEL_DIR/kernel/sys.c"
insert_before_final_return "$KERNEL_DIR/kernel/sys.c" 'SYSCALL_DEFINE1(newuname, struct new_utsname __user *, name)' \
	'nexussu_scrub_utsname(name);'
verify "$KERNEL_DIR/kernel/sys.c" "nexussu_scrub_utsname(name);" "Step 12 (kernel/sys.c uname scrubbing)"

# Step 13: SELinux Write Protection
echo "[*] Step 13: Patching security/selinux/selinuxfs.c (Block SELinux disabling)..."
insert_in_body "$KERNEL_DIR/security/selinux/selinuxfs.c" 'sel_write_enforce(struct file \*file, const char __user \*buf,' \
	'uid_t caller_uid = from_kuid(\&init_user_ns, current_uid()); if (!nexussu_is_manager(caller_uid)) return -EACCES;'
verify "$KERNEL_DIR/security/selinux/selinuxfs.c" "if (!nexussu_is_manager(caller_uid)) return -EACCES;" "Step 13 (security/selinux/selinuxfs.c write protection)"

echo "[+] NexusSU Professional Hooks applied successfully!"
echo "[i] Pristine copies of every file this script touched were saved alongside"
echo "    them as <file>.nexussu.orig -- restore one with 'cp <file>.nexussu.orig <file>'."

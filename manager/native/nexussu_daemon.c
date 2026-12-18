#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <dirent.h>
#include <sys/prctl.h>
#include <sys/stat.h>
#include <unistd.h>

#define NEXUSSU_PRCTL_MAGIC 0x4E535553
#define CMD_REGISTER_MANAGER 5
#define CMD_GRANT_UID 1
#define CMD_ESCALATE_SELF 3
#define CMD_WAIT_FOR_DENY_PID 8
#define CMD_RESET_MANAGER 10 // NEW: Missing define added

#define MODULES_DIR "/data/adb/nexussu/modules"
#define SAFEMODE_PATH "/data/adb/nexussu/safemode"
#define BOOT_ATTEMPTS_PATH "/data/adb/nexussu/boot_attempts"
#define MAX_BOOT_ATTEMPTS 3

void apply_saved_root_grants() {
    FILE *file = fopen("/data/adb/nexussu/granted_uids.txt", "r");
    if (!file) return;
    char line[32];
    prctl(NEXUSSU_PRCTL_MAGIC, CMD_REGISTER_MANAGER, 0, 0, 0);
    while (fgets(line, sizeof(line), file)) {
        int uid = atoi(line);
        if (uid > 0) prctl(NEXUSSU_PRCTL_MAGIC, CMD_GRANT_UID, (unsigned long)uid, 0, 0);
    }
    fclose(file);
}

void execute_module_scripts() {
    DIR *dir = opendir(MODULES_DIR);
    if (!dir) return;
    struct dirent *entry;
    while ((entry = readdir(dir)) != NULL) {
        if (entry->d_name[0] == '.') continue;
        char module_path[512];
        snprintf(module_path, sizeof(module_path), "%s/%s", MODULES_DIR, entry->d_name);
        char disable_path[600];
        snprintf(disable_path, sizeof(disable_path), "%s/disable", module_path);
        if (access(disable_path, F_OK) == 0) continue;
        char script_path[600];
        snprintf(script_path, sizeof(script_path), "%s/service.sh", module_path);
        if (access(script_path, F_OK) == 0) {
            chmod(script_path, 0755);
            char cmd[700];
            snprintf(cmd, sizeof(cmd), "sh %s >/dev/null 2>&1 &", script_path);
            system(cmd);
        }
    }
    closedir(dir);
}

void apply_module_props() {
    DIR *dir = opendir(MODULES_DIR);
    if (!dir) return;
    struct dirent *entry;
    while ((entry = readdir(dir)) != NULL) {
        if (entry->d_name[0] == '.') continue;
        char module_path[512];
        snprintf(module_path, sizeof(module_path), "%s/%s", MODULES_DIR, entry->d_name);
        char disable_path[600];
        snprintf(disable_path, sizeof(disable_path), "%s/disable", module_path);
        if (access(disable_path, F_OK) == 0) continue;
        char prop_path[600];
        snprintf(prop_path, sizeof(prop_path), "%s/system.prop", module_path);
        if (access(prop_path, F_OK) == 0) {
            FILE *prop_file = fopen(prop_path, "r");
            if (!prop_file) continue;
            char line[512];
            while (fgets(line, sizeof(line), prop_file)) {
                if (line[0] == '#' || line[0] == '\n') continue;
                line[strcspn(line, "\n")] = 0;
                char cmd[1024];
                snprintf(cmd, sizeof(cmd), "setprop %s >/dev/null 2>&1 &", line);
                system(cmd);
            }
            fclose(prop_file);
        }
    }
    closedir(dir);
}

// NEW: Clean up modules pending removal (Deferred Uninstall)
void cleanup_removed_modules() {
    DIR *dir = opendir(MODULES_DIR);
    if (!dir) return;

    struct dirent *entry;
    while ((entry = readdir(dir)) != NULL) {
        if (entry->d_name[0] == '.') continue;

        char module_path[512];
        snprintf(module_path, sizeof(module_path), "%s/%s", MODULES_DIR, entry->d_name);

        char remove_path[600];
        snprintf(remove_path, sizeof(remove_path), "%s/remove", module_path);
        
        if (access(remove_path, F_OK) == 0) {
            // Run uninstall.sh if it exists
            char script_path[600];
            snprintf(script_path, sizeof(script_path), "%s/uninstall.sh", module_path);
            if (access(script_path, F_OK) == 0) {
                chmod(script_path, 0755);
                char cmd[700];
                snprintf(cmd, sizeof(cmd), "sh %s >/dev/null 2>&1", script_path);
                system(cmd);
            }
            
            // Unmount system files
            char system_path[600];
            snprintf(system_path, sizeof(system_path), "%s/system", module_path);
            if (access(system_path, F_OK) == 0) {
                char cmd[700];
                snprintf(cmd, sizeof(cmd), "find %s -type f | while read file; do target_path=$(echo $file | sed 's|%s|/system|'); umount $target_path 2>/dev/null; done", system_path, system_path);
                system(cmd);
            }
            
            // Delete the folder
            char rm_cmd[700];
            snprintf(rm_cmd, sizeof(rm_cmd), "rm -rf %s", module_path);
            system(rm_cmd);
        }
    }
    closedir(dir);
}

// Safe Mode: the manager UI's "Safe Mode" toggle just touches/removes this
// marker file; this is what actually honors it by skipping module code.
int is_safe_mode(void) {
    return access(SAFEMODE_PATH, F_OK) == 0;
}

// Boot-loop protection. A broken module's service.sh or system.prop is the
// most likely way a boot gets stuck, so the daemon keeps a persistent
// counter of consecutive FAILED boots and, before running any module code,
// checks whether it has climbed too high.
//
// The counter only goes up here; something else has to bring it back down
// on a successful boot. The manager app's BootCompletedReceiver does that:
// once BOOT_COMPLETED fires and stays up for a short settle delay, it
// writes 0 back into BOOT_ATTEMPTS_PATH. So the counter only keeps
// climbing across boots that never got that far -- i.e. actual bootloops.
//
// If it reaches MAX_BOOT_ATTEMPTS, this auto-enables safe mode (writing
// "auto" instead of the empty marker the UI toggle writes, so the UI can
// tell the two apart and explain what happened) and resets the counter to
// 0, so it reacts once per loop instead of re-tripping forever.
void check_boot_loop_protection(void) {
    mkdir("/data/adb/nexussu", 0700); // best-effort; fine if it already exists

    int attempts = 0;
    FILE *f = fopen(BOOT_ATTEMPTS_PATH, "r");
    if (f) {
        if (fscanf(f, "%d", &attempts) != 1) attempts = 0;
        fclose(f);
    }
    if (attempts < 0) attempts = 0;
    attempts++;

    if (attempts >= MAX_BOOT_ATTEMPTS) {
        fprintf(stderr, "[nexussu] %d consecutive failed boots detected -- auto-enabling safe mode\n", attempts);
        FILE *sf = fopen(SAFEMODE_PATH, "w");
        if (sf) { fputs("auto", sf); fclose(sf); }
        attempts = 0;
    }

    FILE *wf = fopen(BOOT_ATTEMPTS_PATH, "w");
    if (wf) { fprintf(wf, "%d", attempts); fclose(wf); }
}

void isolate_pid(int pid) {
    char cmd[512];
    snprintf(cmd, sizeof(cmd), "nsenter -t %d -m -- sh -c 'cat /proc/%d/mounts | grep nexussu | cut -d \\  -f 2 | xargs -r umount -l 2>/dev/null' >/dev/null 2>&1 &", pid, pid);
    system(cmd);
}

// NEW: Apply Play Integrity property spoofing
void apply_spoof_props() {
    FILE *file = fopen("/data/adb/nexussu/spoof.prop", "r");
    if (!file) return;
    
    char line[512];
    while (fgets(line, sizeof(line), file)) {
        if (line[0] == '#' || line[0] == '\n') continue;
        line[strcspn(line, "\n")] = 0;
        
        char prop[256];
        char val[256];
        char *eq = strchr(line, '=');
        if (eq) {
            int prop_len = eq - line;
            strncpy(prop, line, prop_len);
            prop[prop_len] = '\0';
            strcpy(val, eq + 1);
            
            char cmd[512];
            snprintf(cmd, sizeof(cmd), "resetprop %s \"%s\" >/dev/null 2>&1 &", prop, val);
            system(cmd);
        }
    }
    fclose(file);
}

int main(int argc, char *argv[]) {
    // Allow the daemon to be run as a one-off command to reset the manager UID
    if (argc > 1 && strcmp(argv[1], "--reset-manager") == 0) {
        prctl(NEXUSSU_PRCTL_MAGIC, CMD_REGISTER_MANAGER, 0, 0, 0); // Temp register as root
        prctl(NEXUSSU_PRCTL_MAGIC, CMD_RESET_MANAGER, 0, 0, 0);
        return 0;
    }

    const char *old_path = getenv("PATH");
    char new_path[512];
    if (old_path) snprintf(new_path, sizeof(new_path), "/data/adb/nexussu/bin:%s", old_path);
    else snprintf(new_path, sizeof(new_path), "/data/adb/nexussu/bin:/system/bin:/system/xbin:/vendor/bin");
    setenv("PATH", new_path, 1);

    // Daemon does NOT register as manager. It runs as UID 0, so kernel allows it.
    prctl(NEXUSSU_PRCTL_MAGIC, CMD_ESCALATE_SELF, 0, 0, 0);

    check_boot_loop_protection(); // NEW: auto-trip safe mode after repeated failed boots

    cleanup_removed_modules(); // NEW: Delete modules pending removal
    apply_saved_root_grants();
    if (is_safe_mode()) {
        // Root itself (grants + SELinux/stealth hooks, already applied via
        // the kernel) stays usable in safe mode -- only third-party module
        // code, the actual likely cause of a bootloop, is skipped.
        fprintf(stderr, "[nexussu] safe mode active -- skipping module scripts and system.prop overlays\n");
    } else {
        execute_module_scripts();
        apply_module_props();
    }
    apply_spoof_props(); // NEW: Apply spoofed properties
    
    // Zero Battery Drain MagiskHide Loop
    while(1) {
        // This call blocks (sleeps) until the kernel wakes it up!
        int pid = prctl(NEXUSSU_PRCTL_MAGIC, CMD_WAIT_FOR_DENY_PID, 0, 0, 0);
        if (pid > 0) {
            isolate_pid(pid);
        }
    }
    
    return 0;
}

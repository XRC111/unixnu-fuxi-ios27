// SPDX-License-Identifier: MIT
// Rate-limited serial console os_log relay for fuxi iOS 27.
//
// The prebuilt upstream fuxi-logdump binary in wifi-prebuilt relays Default/Error/Fault lines with a
// single shared windowLines budget (60 lines/s). When locationd or audiomxd hits an XPC retry loop
// ("failed to do a bootstrap look-up: xpc_error=[3: No such process]"), that one loop consumes the
// entire shared budget every second and floods the slow 115200-baud console (~842 critical lines
// throttled), starving installd / MobileInstallation / AppSync / SpringBoard messages on serial.
//
// This relay:
//  1. Streams flags=0 (Default/Error/Fault only, never INFO/DEBUG) via LoggingSupport.
//  2. Filters unwanted processes BEFORE os_log_copy_formatted_message(), so firehose daemons
//     (locationd/audiomxd by default) cost no formatting CPU on the log relay thread.
//  3. Applies a global console budget (15 lines/s) AND a per-process budget (4 lines/s) AND a
//     duplicate-prefix suppressor (same pid + 64-byte prefix at most 3 times per 5 s window).
//  4. Includes installer, install coordination, installd, backboardd and SpringBoard processes by
//     default so install failures and UI/GPU faults are visible on serial without being drowned out.

#import <Foundation/Foundation.h>
#include <dlfcn.h>
#include <fcntl.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unistd.h>

typedef struct fx_stream_entry {
    uint32_t type;
    int32_t pid;
    uint64_t proc_id;
    uint64_t word16;
    uint64_t word24;
    uint64_t word32;
    uint64_t word40;
    uint64_t word48;
    uint64_t word56;
    uint8_t rest[];
} fx_stream_entry;
typedef bool (^fx_stream_block)(fx_stream_entry *entry, int error);

static const char *const kDefaultProcesses[] = {
    "installd", "MobileInstallationHelperService", "installcoordinationd", "lsd",
    "FuxiInstaller", "SpringBoard", "backboardd", "ReportCrash", "ReportCrashService",
    "AppStore", "appstored", "itunesstored", "amsengagementd", "storekitd",
    "wifid", "configd", "CommCenter", "mobileactivationd",
    "NativeAdrenoMetalPlugin.dylib",
};
static char gProcesses[64][48];
static unsigned gProcessCount;
static const char *const kExcludedFromConsole[] = { "locationd", "audiomxd" };

static FILE *gFile;
static size_t gFileBytes;
static const size_t kFileCap = 4u << 20;

static void loadProcesses(void)
{
    FILE *f = fopen("/private/var/ngpu/etc/logdump/processes.txt", "r");
    char line[64];
    while (f && fgets(line, sizeof line, f) && gProcessCount < 64) {
        line[strcspn(line, "\r\n#")] = 0;
        if (line[0]) strlcpy(gProcesses[gProcessCount++], line, sizeof gProcesses[0]);
    }
    if (f) fclose(f);
    if (gProcessCount) return;
    for (unsigned i = 0; i < sizeof kDefaultProcesses / sizeof kDefaultProcesses[0] && i < 64; ++i)
        strlcpy(gProcesses[gProcessCount++], kDefaultProcesses[i], sizeof gProcesses[0]);
}

static bool plausible(uint64_t p)
{
    return p >= 0x100000000ULL && p < 0x1000000000ULL;
}

static const char *imagePath(const fx_stream_entry *e, size_t *messageOffset)
{
    static const size_t at[] = {28, 20, 40, 32};
    for (unsigned k = 0; k < 4; ++k) {
        uint64_t p;
        memcpy(&p, (const uint8_t *)e + at[k], 8);
        if (plausible(p) && *(const char *)(uintptr_t)p == '/') {
            *messageOffset = at[k] + 24;
            return (const char *)(uintptr_t)p;
        }
    }
    return NULL;
}

static bool wanted(const char *name, const char *path)
{
    for (unsigned i = 0; i < sizeof kExcludedFromConsole / sizeof kExcludedFromConsole[0]; ++i) {
        if (!strcmp(name, kExcludedFromConsole[i])) return false;
    }
    for (unsigned i = 0; i < gProcessCount; ++i) {
        if (!strcmp(name, gProcesses[i])) return true;
        if (strchr(gProcesses[i], '/') && strstr(path, gProcesses[i])) return true;
        if (!strncmp(gProcesses[i], "Fuxi", 4) && !strncmp(name, "Fuxi", 4)) return true;
    }
    return false;
}

static double nowMono(void)
{
    struct timespec t;
    clock_gettime(CLOCK_MONOTONIC, &t);
    return (double)t.tv_sec + t.tv_nsec / 1e9;
}

typedef struct procWindow {
    char name[32];
    double start;
    unsigned count;
} procWindow;
static procWindow gProcWin[96];

typedef struct dupSlot {
    int32_t pid;
    uint32_t hash;
    double start;
    unsigned count;
} dupSlot;
static dupSlot gDup[64];

static uint32_t hashPrefix(const char *s)
{
    uint32_t h = 2166136261u;
    for (unsigned i = 0; i < 64 && s[i]; ++i) {
        h ^= (uint8_t)s[i];
        h *= 16777619u;
    }
    return h ? h : 1u;
}

static bool allowDuplicate(int32_t pid, const char *text, double t)
{
    uint32_t h = hashPrefix(text);
    int oldest = 0;
    double oldestStart = gDup[0].start;
    for (int i = 0; i < 64; ++i) {
        if (gDup[i].pid == pid && gDup[i].hash == h && (t - gDup[i].start) < 5.0) {
            if (++gDup[i].count <= 3) return true;
            return false;
        }
        if (gDup[i].start < oldestStart) { oldestStart = gDup[i].start; oldest = i; }
    }
    gDup[oldest].pid = pid;
    gDup[oldest].hash = h;
    gDup[oldest].start = t;
    gDup[oldest].count = 1;
    return true;
}

static bool allowProcess(const char *name, double t)
{
    int slot = -1;
    for (int i = 0; i < 96; ++i) {
        if (gProcWin[i].name[0] && !strcmp(gProcWin[i].name, name)) {
            if (t - gProcWin[i].start >= 1.0) { gProcWin[i].start = t; gProcWin[i].count = 0; }
            if (gProcWin[i].count >= 4) return false;
            ++gProcWin[i].count;
            return true;
        }
        if (!gProcWin[i].name[0] && slot < 0) slot = i;
    }
    if (slot < 0) slot = 0;
    strlcpy(gProcWin[slot].name, name, sizeof gProcWin[slot].name);
    gProcWin[slot].start = t;
    gProcWin[slot].count = 1;
    return true;
}

int main(void)
{
    @autoreleasepool {
        const int console = open("/dev/console", O_WRONLY | O_NOCTTY);
        if (console >= 0) {dup2(console, 1); dup2(console, 2); if (console > 2) close(console);}
        setvbuf(stdout, NULL, _IOLBF, 0);
        loadProcesses();
        gFile = fopen("/private/var/db/fuxi-logdump.log", "w");
        void *ls = dlopen("/System/Library/PrivateFrameworks/LoggingSupport.framework/LoggingSupport", RTLD_NOW);
        void *(*forPid)(pid_t, uint32_t, fx_stream_block) = ls ? (void *(*)(pid_t, uint32_t, fx_stream_block))dlsym(ls, "os_activity_stream_for_pid") : NULL;
        void (*resume)(void *) = ls ? (void (*)(void *))dlsym(ls, "os_activity_stream_resume") : NULL;
        char *(*formatted)(void *) = ls ? (char *(*)(void *))dlsym(ls, "os_log_copy_formatted_message") : NULL;
        printf("FXLOG start (rate-limited fuxi-logrelay): LoggingSupport %d stream %d resume %d format %d processes %u\n",
               ls != NULL, forPid != NULL, resume != NULL, formatted != NULL, gProcessCount);
        if (!forPid || !resume || !formatted) {sleep(3600); return 1;}
        static double windowStart;
        static unsigned windowLines, dropped, filtered, printed;
        const double started = nowMono();
        void *stream = forPid(-1, 0, ^bool(fx_stream_entry *entry, int error) {
            if (error || !entry) return true;
            if (entry->type != 0x400 && entry->type != 0x480) return true;
            size_t offset = 0;
            const char *path = imagePath(entry, &offset);
            if (!path) return true;
            const char *name = strrchr(path, '/');
            name = name ? name + 1 : path;
            if (!wanted(name, path)) { ++filtered; return true; }
            char *text = formatted((uint8_t *)entry + offset);
            if (!text) return true;
            const double t = nowMono();
            const double at = t - started;
            if (gFile && gFileBytes < kFileCap) {
                const int n = fprintf(gFile, "%9.3f %s[%d] %.500s\n", at, name, entry->pid, text);
                if (n > 0) gFileBytes += (size_t)n;
                fflush(gFile);
            }
            const bool ok = allowProcess(name, t) && allowDuplicate(entry->pid, text, t);
            if (t - windowStart >= 1.0) {
                if (dropped || filtered) {
                    printf("FXLOG %9.3f (throttled %u console-rate, filtered %u excluded-process; printed %u)\n",
                           at, dropped, filtered, printed);
                }
                windowStart = t; windowLines = 0; dropped = 0; filtered = 0;
            }
            if (ok && windowLines < 15u) {
                ++windowLines;
                ++printed;
                printf("FXLOG %9.3f %s[%d] %.260s\n", at, name, entry->pid, text);
            } else {
                ++dropped;
            }
            free(text);
            return true;
        });
        printf("FXLOG stream %s\n", stream ? "open" : "failed");
        if (!stream) {sleep(3600); return 1;}
        resume(stream);
        for (;;) sleep(300);
    }
}

//
//  ISHKernel.m
//  Antigravity for iOS — iSH-ARM64 kernel bridge
//  Adapted from OpenMinis/OpenMinis (GPL-3.0) for OpenMinis/ish-arm64.
//

#import "ISHKernel.h"
#import "CurrentRoot.h"

#include <sys/un.h>
#include <mach/mach.h>
#include <os/proc.h>
#include <pthread.h>
#include <sys/mman.h>
#include <stdatomic.h>
#include <stdlib.h>
#include <errno.h>
#include <sys/syslimits.h>
#include <signal.h>
#include <unistd.h>
#include <execinfo.h>
#include <netinet/in.h>
#include <arpa/inet.h>
#include <netdb.h>
#include <resolv.h>
#include <time.h>

#include "ish/kernel/init.h"
#include "ish/kernel/task.h"
#include "ish/kernel/calls.h"
#include "ish/kernel/fs.h"
#include "ish/fs/fake.h"
#include "ish/fs/tty.h"
#include "ish/fs/dev.h"
#include "ish/fs/devices.h"
#include "ish/fs/path.h"
#include "ish/fs/fd.h"
#include "ish/emu/cpu.h"
#include "ish/kernel/mm.h"
#include "ish/cpu-offsets.h"

// AOJIT entry points provided by libish (-Djit=true -Djit_emit=false)
extern int jit_control(const char *cmd, size_t len);
extern size_t jit_describe(char *buf, size_t size);
extern bool jit_crash_sync(void *ucontext) __attribute__((weak_import));

// Thread-local JIT recovery state (defined in asbestos.c / calls.c / entry.S)
extern __thread volatile sig_atomic_t in_jit;
extern __thread volatile uint64_t jit_saved_pc;
extern __thread int ish_thread_marker;
extern void jit_crash_trampoline(void);
extern __thread volatile uint64_t jit_last_host_fault;
extern __thread volatile uint64_t jit_last_x7;
extern __thread volatile uint64_t jit_last_x10;
extern __thread volatile int jit_crash_count;

// External kernel hooks
extern void (*exit_hook)(struct task *task, int code);
extern void (*die_handler)(const char *msg);
extern const char *sock_tmp_prefix;
extern const char *uname_hostname_override;

NSNotificationName const ISHProcessExitedNotification = @"ISHProcessExited";
NSNotificationName const ISHTerminalOutputNotification = @"ISHTerminalOutput";
static NSString *const AOJITEnabledDefaultsKey = @"aojitEnabled";

static ISHKernel *g_sharedKernel = nil;

#pragma mark - Fork Memory Guard

#define AGY_FORK_GUARD_FRACTION      4
#define AGY_FORK_GUARD_FLOOR_BYTES   (500ULL * 1024 * 1024)
#define AGY_FORK_GUARD_CEIL_BYTES    (2048ULL * 1024 * 1024)
#define AGY_FORK_GUARD_POLL_US       (50 * 1000)
#define AGY_FORK_GUARD_MAX_WAIT_US   (2 * 1000000)
#define AGY_FORK_GUARD_TTL_NS        (250ULL * NSEC_PER_MSEC)

static atomic_uint_fast32_t g_fork_pressure = ATOMIC_VAR_INIT(0);
static dispatch_source_t g_fork_pressure_source = nil;
static uint64_t g_fork_max_footprint = AGY_FORK_GUARD_FLOOR_BYTES;
static _Atomic uint64_t g_fork_footprint_cached = 0;
static _Atomic uint64_t g_fork_footprint_stamp = 0;

static uint64_t agy_compute_fork_ceiling(void) {
    uint64_t ram = [NSProcessInfo processInfo].physicalMemory;
    if (ram == 0) return AGY_FORK_GUARD_FLOOR_BYTES;
    uint64_t ceiling = ram / AGY_FORK_GUARD_FRACTION;
    if (ceiling < AGY_FORK_GUARD_FLOOR_BYTES) ceiling = AGY_FORK_GUARD_FLOOR_BYTES;
    if (ceiling > AGY_FORK_GUARD_CEIL_BYTES) ceiling = AGY_FORK_GUARD_CEIL_BYTES;
    return ceiling;
}

static void agy_start_pressure_source(void) {
    if (g_fork_pressure_source != nil) return;
    g_fork_pressure_source = dispatch_source_create(
        DISPATCH_SOURCE_TYPE_MEMORYPRESSURE, 0,
        DISPATCH_MEMORYPRESSURE_NORMAL | DISPATCH_MEMORYPRESSURE_WARN | DISPATCH_MEMORYPRESSURE_CRITICAL,
        dispatch_get_global_queue(QOS_CLASS_UTILITY, 0));
    if (!g_fork_pressure_source) return;
    dispatch_source_set_event_handler(g_fork_pressure_source, ^{
        unsigned long flags = dispatch_source_get_data(g_fork_pressure_source);
        uint32_t level = 0;
        if (flags & DISPATCH_MEMORYPRESSURE_CRITICAL) level = 2;
        else if (flags & DISPATCH_MEMORYPRESSURE_WARN) level = 1;
        atomic_store_explicit(&g_fork_pressure, level, memory_order_relaxed);
    });
    dispatch_resume(g_fork_pressure_source);
}

static uint64_t agy_read_phys_footprint(void) {
    task_vm_info_data_t info;
    mach_msg_type_number_t count = TASK_VM_INFO_COUNT;
    if (task_info(mach_task_self(), TASK_VM_INFO, (task_info_t)&info, &count) != KERN_SUCCESS)
        return 0;
    return (uint64_t)info.phys_footprint;
}

static uint64_t agy_cached_phys_footprint(void) {
    static mach_timebase_info_data_t tb;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ mach_timebase_info(&tb); });

    uint64_t now = mach_absolute_time();
    uint64_t stamp = atomic_load_explicit(&g_fork_footprint_stamp, memory_order_relaxed);
    if (stamp != 0 && tb.denom != 0) {
        uint64_t elapsed_ns = ((now - stamp) * tb.numer) / tb.denom;
        if (elapsed_ns < AGY_FORK_GUARD_TTL_NS) {
            return atomic_load_explicit(&g_fork_footprint_cached, memory_order_relaxed);
        }
    }
    uint64_t fp = agy_read_phys_footprint();
    atomic_store_explicit(&g_fork_footprint_cached, fp, memory_order_relaxed);
    atomic_store_explicit(&g_fork_footprint_stamp, now, memory_order_relaxed);
    return fp;
}

static int agy_fork_memory_guard(void) {
    uint64_t fp = agy_cached_phys_footprint();
    if (fp == 0 || fp < g_fork_max_footprint) return 0;

    uint32_t pressure = atomic_load_explicit(&g_fork_pressure, memory_order_relaxed);
    BOOL farOver = fp > g_fork_max_footprint + (g_fork_max_footprint / 2);
    if (pressure == 0 && !farOver) return 0;

    useconds_t waited = 0;
    while (waited < AGY_FORK_GUARD_MAX_WAIT_US) {
        usleep(AGY_FORK_GUARD_POLL_US);
        waited += AGY_FORK_GUARD_POLL_US;
        fp = agy_read_phys_footprint();
        atomic_store_explicit(&g_fork_footprint_cached, fp, memory_order_relaxed);
        atomic_store_explicit(&g_fork_footprint_stamp, mach_absolute_time(), memory_order_relaxed);
        if (atomic_load_explicit(&g_fork_pressure, memory_order_relaxed) == 0 &&
            fp <= g_fork_max_footprint + (g_fork_max_footprint / 2)) {
            return 0;
        }
        if (fp == 0 || fp < g_fork_max_footprint) return 0;
    }
    return 0;
}

#pragma mark - Live Memory & Thermal Fork-Rate Governors

static void ish_memory_governor_tick(bool pressureCritical) {
    uint64_t fp = agy_read_phys_footprint();
    uint64_t avail = (uint64_t)os_proc_available_memory();
    if (fp == 0 || avail == 0) return;
    ish_set_memory_status(fp + avail, avail, pressureCritical);
}

static void ish_memory_governor_start(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        dispatch_queue_t q = dispatch_get_global_queue(QOS_CLASS_UTILITY, 0);
        static dispatch_source_t timer;
        timer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, q);
        dispatch_source_set_timer(timer, DISPATCH_TIME_NOW, 250 * NSEC_PER_MSEC, 50 * NSEC_PER_MSEC);
        dispatch_source_set_event_handler(timer, ^{ ish_memory_governor_tick(false); });
        dispatch_resume(timer);

        static dispatch_source_t pressure;
        pressure = dispatch_source_create(DISPATCH_SOURCE_TYPE_MEMORYPRESSURE, 0,
                                          DISPATCH_MEMORYPRESSURE_WARN | DISPATCH_MEMORYPRESSURE_CRITICAL, q);
        dispatch_source_set_event_handler(pressure, ^{
            bool critical = (dispatch_source_get_data(pressure) & DISPATCH_MEMORYPRESSURE_CRITICAL) != 0;
            ish_memory_governor_tick(critical);
        });
        dispatch_resume(pressure);
    });
    ish_memory_governor_tick(false);
}

static unsigned agy_fork_rate_for_thermal(NSProcessInfoThermalState st) {
    switch (st) {
        case NSProcessInfoThermalStateNominal:  return 400;
        case NSProcessInfoThermalStateFair:     return 250;
        case NSProcessInfoThermalStateSerious:  return 120;
        case NSProcessInfoThermalStateCritical: return 60;
    }
    return 250;
}

static void agy_apply_fork_rate(void) {
    unsigned rate = agy_fork_rate_for_thermal([NSProcessInfo processInfo].thermalState);
    ish_set_fork_rate_limit(rate, rate * 2);
}

static void agy_start_fork_rate_governor(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        agy_apply_fork_rate();
        [[NSNotificationCenter defaultCenter] addObserverForName:NSProcessInfoThermalStateDidChangeNotification
                                                          object:nil
                                                           queue:nil
                                                      usingBlock:^(NSNotification *note) {
            (void)note;
            agy_apply_fork_rate();
        }];
    });
}

#pragma mark - JIT Crash Recovery Handler

static struct sigaction g_prev_crash_actions[NSIG];

static void *jit_altstack_alloc(size_t size) {
    size_t page = (size_t)getpagesize();
    size = (size + page - 1) & ~(page - 1);
    size_t total = size + 2 * page;
    char *base = mmap(NULL, total, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANON, -1, 0);
    if (base == MAP_FAILED) return NULL;
    if (mprotect(base, page, PROT_NONE) != 0 || mprotect(base + page + size, page, PROT_NONE) != 0) {
        munmap(base, total);
        return NULL;
    }
    return base + page;
}

static void forward_non_ish_signal(int sig, siginfo_t *info, void *ctx) {
    if (sig > 0 && sig < NSIG) {
        sigaction(sig, &g_prev_crash_actions[sig], NULL);
    } else {
        signal(sig, SIG_DFL);
    }
    // Returning for synchronous faults (SIGSEGV/SIGBUS/SIGILL) re-faults cleanly under SIG_DFL.
    if (info == NULL || info->si_code <= 0) {
        raise(sig);
    }
    (void)ctx;
}

static void jit_crash_handler(int sig, siginfo_t *info, void *ctx) {
    if (pthread_main_np()) {
        forward_non_ish_signal(sig, info, ctx);
        return;
    }
#ifdef __aarch64__
    if ((sig == SIGSEGV || sig == SIGBUS) && in_jit) {
        ucontext_t *uc = (ucontext_t *)ctx;
        uint64_t cpu_ptr = uc->uc_mcontext->__ss.__x[1];
        uint64_t exit_sp = *(uint64_t *)(cpu_ptr + LOCAL_jit_exit_sp);
        uint64_t cur_sp = uc->uc_mcontext->__ss.__sp;
        uint64_t stack_top = (uint64_t)pthread_get_stackaddr_np(pthread_self());
        bool sp_ok = exit_sp != 0 && (exit_sp & 0xf) == 0 && exit_sp > cur_sp && exit_sp <= stack_top;
        if (sp_ok) {
            if (jit_crash_sync) jit_crash_sync(uc);

            uint64_t x7 = uc->uc_mcontext->__ss.__x[7];
            uint64_t x10 = uc->uc_mcontext->__ss.__x[10];
            uint64_t guest_addr = (x7 - x10) & 0xffffffffffffULL;

            jit_last_host_fault = (uint64_t)info->si_addr;
            jit_last_x7 = x7;
            jit_last_x10 = x10;
            jit_crash_count++;

            uint64_t esr = uc->uc_mcontext->__es.__esr;
            bool was_write = (esr & 0x40) != 0;

            *(uint64_t *)(cpu_ptr + CPU_segfault_addr) = guest_addr;
            *(bool *)(cpu_ptr + CPU_segfault_was_write) = was_write;
            *(uint64_t *)(cpu_ptr + CPU_pc) = (uint64_t)jit_saved_pc;

            uc->uc_mcontext->__ss.__sp = exit_sp;
            uc->uc_mcontext->__ss.__pc = (uint64_t)jit_crash_trampoline;

            sigset_t unblock;
            sigemptyset(&unblock);
            sigaddset(&unblock, sig);
            sigprocmask(SIG_UNBLOCK, &unblock, NULL);
            return;
        }
    }
#endif
    if (!ish_thread_marker) {
        forward_non_ish_signal(sig, info, ctx);
        return;
    }

    char buf[256];
    int len = snprintf(buf, sizeof(buf), "\n=== iSH GUEST CRASH: signal %d addr %p ===\n", sig, info ? info->si_addr : NULL);
    write(STDERR_FILENO, buf, len);

    sigset_t all;
    sigfillset(&all);
    pthread_sigmask(SIG_BLOCK, &all, NULL);
    select(0, NULL, NULL, NULL, NULL);
    __builtin_unreachable();
}

static void embedded_die_handler(const char *msg) {
    char buf[1024];
    int len = snprintf(buf, sizeof(buf), "\n=== iSH FATAL: %s ===\n", msg);
    write(STDERR_FILENO, buf, len);
    NSLog(@"ISHKernel: die() called: %s", msg);

    sigset_t all;
    sigfillset(&all);
    pthread_sigmask(SIG_BLOCK, &all, NULL);
    select(0, NULL, NULL, NULL, NULL);
    __builtin_unreachable();
}

static void install_jit_crash_handler(void) {
    stack_t old;
    if (sigaltstack(NULL, &old) != 0 || (old.ss_flags & SS_DISABLE) || old.ss_sp == NULL) {
        void *altstack = jit_altstack_alloc(SIGSTKSZ);
        if (altstack != NULL) {
            stack_t ss = {.ss_sp = altstack, .ss_size = SIGSTKSZ};
            sigaltstack(&ss, NULL);
        }
    }
    struct sigaction sa = {0};
    sa.sa_sigaction = jit_crash_handler;
    sa.sa_flags = SA_SIGINFO | SA_ONSTACK;
    const int crash_signals[] = { SIGSEGV, SIGBUS, SIGILL, SIGTRAP };
    for (size_t i = 0; i < sizeof(crash_signals) / sizeof(crash_signals[0]); i++) {
        int s = crash_signals[i];
        struct sigaction prev;
        if (sigaction(s, NULL, &prev) == 0 &&
            !((prev.sa_flags & SA_SIGINFO) && prev.sa_sigaction == jit_crash_handler)) {
            g_prev_crash_actions[s] = prev;
        }
        sigaction(s, &sa, NULL);
    }
}

#pragma mark - TTY Driver & Process Exit Hook

static int ish_tty_write(struct tty *tty, const void *buf, size_t len, bool blocking) {
    (void)tty; (void)blocking;
    if (len == 0) return 0;
    NSData *data = [NSData dataWithBytes:buf length:len];
    dispatch_async(dispatch_get_main_queue(), ^{
        if (g_sharedKernel.outputCallback) {
            g_sharedKernel.outputCallback(data);
        }
        [[NSNotificationCenter defaultCenter]
            postNotificationName:ISHTerminalOutputNotification
            object:nil
            userInfo:@{@"data": data}];
    });
    return (int)len;
}

static int ish_tty_init(struct tty *tty) { (void)tty; return 0; }
static void ish_tty_cleanup(struct tty *tty) { (void)tty; }

static struct tty_driver_ops ish_console_ops = {
    .init = ish_tty_init,
    .write = ish_tty_write,
    .cleanup = ish_tty_cleanup,
};

DEFINE_TTY_DRIVER(ish_console_driver, &ish_console_ops, TTY_CONSOLE_MAJOR, 8);
static struct tty_driver ish_pty_driver = {.ops = &ish_console_ops};

static void handle_process_exit(struct task *task, int code) {
    if (task->parent != NULL && task->parent->parent != NULL) return;
    pid_t pid = task->pid;
    dispatch_async(dispatch_get_main_queue(), ^{
        [[NSNotificationCenter defaultCenter]
            postNotificationName:ISHProcessExitedNotification
            object:nil
            userInfo:@{@"pid": @(pid), @"code": @(code)}];
    });
}

#pragma mark - Background CPU Governor (Closed-Loop Sliding Window)

static _Atomic int g_throttle_ratio_q16 = 0;
static _Atomic uint64_t g_throttle_sleep_total = 0;
static _Atomic uint64_t g_throttle_sleep_ns_total = 0;

#define THROTTLE_DEBT_CLAMP_NS   (2000ULL * 1000000ULL)
#define THROTTLE_DEEP_CLAMP_NS   (10000ULL * 1000000ULL)
#define THROTTLE_DEEP_RATIO_Q16  ((int)((0.95 / 0.05) * 65536))
#define THROTTLE_EAGER_DEBT_NS   (20ULL * 1000000ULL)

static int ish_throttle_trampoline(void) {
    int ratio = atomic_load_explicit(&g_throttle_ratio_q16, memory_order_relaxed);
    if (ratio <= 0) return 0;

    static __thread uint64_t last_ts = 0;
    static __thread uint64_t owed_ns = 0;
    static __thread unsigned tick_count = 0;
    uint64_t now = clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW);

    if (last_ts == 0) {
        last_ts = now;
        uint64_t seed = (10000000ULL * (uint64_t)ratio) >> 16;
        if (seed > THROTTLE_DEBT_CLAMP_NS) seed = THROTTLE_DEBT_CLAMP_NS;
        owed_ns = seed;
        tick_count = 0;
    } else {
        uint64_t elapsed = now - last_ts;
        last_ts = now;
        if (elapsed > 500000000ULL) { tick_count = 0; owed_ns = 0; return 0; }
        owed_ns += (elapsed * (uint64_t)ratio) >> 16;
    }

    if (owed_ns < THROTTLE_EAGER_DEBT_NS && ++tick_count < 10) return 0;
    tick_count = 0;
    if (owed_ns == 0) return 0;

    uint64_t clamp = ratio >= THROTTLE_DEEP_RATIO_Q16 ? THROTTLE_DEEP_CLAMP_NS : THROTTLE_DEBT_CLAMP_NS;
    if (owed_ns > clamp) owed_ns = clamp;

    atomic_fetch_add_explicit(&g_throttle_sleep_total, 1, memory_order_relaxed);
    atomic_fetch_add_explicit(&g_throttle_sleep_ns_total, owed_ns, memory_order_relaxed);

    uint64_t remaining = owed_ns;
    while (remaining > 0) {
        if (atomic_load_explicit(&g_throttle_ratio_q16, memory_order_relaxed) <= 0) break;
        if (current != NULL && current->pending != 0) break;
        uint64_t slice = remaining > 100000000ULL ? 100000000ULL : remaining;
        struct timespec ts = { .tv_sec = 0, .tv_nsec = (long)slice };
        nanosleep(&ts, NULL);
        remaining -= slice;
    }
    owed_ns = 0;
    last_ts = clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW);
    return 0;
}

#define GOV_CADENCE_NS      (100ULL * 1000000ULL)
#define GOV_SLOTS           601
#define GOV_RATE_LOOKBACK   10
#define GOV_SOFT_CPU_S      30.0
#define GOV_HARD_CPU_S      38.0
#define GOV_RED_EXIT_CPU_S  32.0
#define GOV_YELLOW_MIN_DUTY 0.15
#define GOV_RED_DUTY        0.03
#define GOV_STARTUP_CAP_NS  (2ULL * 1000000000ULL)

static dispatch_queue_t  g_gov_queue;
static dispatch_source_t g_gov_timer;
static uint64_t g_gov_cpu_ns[GOV_SLOTS];
static uint64_t g_gov_wall_ns[GOV_SLOTS];
static int      g_gov_head;
static int      g_gov_count;
static int      g_gov_zone;
static uint64_t g_gov_begin_ts;
static _Atomic int      g_gov_pub_running;
static _Atomic int      g_gov_pub_zone;
static _Atomic uint64_t g_gov_pub_w_ms;
static _Atomic uint64_t g_gov_pub_r_milli;
static _Atomic uint64_t g_gov_pub_t_ms;

static uint64_t gov_process_cpu_ns(void) {
    mach_task_basic_info_data_t basic;
    mach_msg_type_number_t bcount = MACH_TASK_BASIC_INFO_COUNT;
    task_thread_times_info_data_t times;
    mach_msg_type_number_t tcount = TASK_THREAD_TIMES_INFO_COUNT;
    if (task_info(mach_task_self(), MACH_TASK_BASIC_INFO, (task_info_t)&basic, &bcount) != KERN_SUCCESS) return 0;
    if (task_info(mach_task_self(), TASK_THREAD_TIMES_INFO, (task_info_t)&times, &tcount) != KERN_SUCCESS) return 0;
    uint64_t us = (uint64_t)basic.user_time.seconds * 1000000ULL + basic.user_time.microseconds
                + (uint64_t)basic.system_time.seconds * 1000000ULL + basic.system_time.microseconds
                + (uint64_t)times.user_time.seconds * 1000000ULL + times.user_time.microseconds
                + (uint64_t)times.system_time.seconds * 1000000ULL + times.system_time.microseconds;
    return us * 1000ULL;
}

static const char *gov_zone_name(int zone) {
    return zone == 2 ? "RED" : (zone == 1 ? "YELLOW" : "GREEN");
}

static void gov_poke_all_tasks(void) {
    if (trylock(&pids_lock) != 0) return;
    for (int i = 1; i < MAX_PID; i++) {
        struct pid *pid = pid_get(i);
        if (pid == NULL || pid->task == NULL) continue;
        cpu_poke(&pid->task->cpu);
    }
    unlock(&pids_lock);
}

static void gov_tick(void) {
    uint64_t now = clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW);
    uint64_t cpu = gov_process_cpu_ns();
    if (cpu == 0) return;

    g_gov_cpu_ns[g_gov_head] = cpu;
    g_gov_wall_ns[g_gov_head] = now;
    int newest = g_gov_head;
    g_gov_head = (g_gov_head + 1) % GOV_SLOTS;
    if (g_gov_count < GOV_SLOTS) g_gov_count++;

    int span = g_gov_count - 1;
    if (span < 1) return;
    int oldest = newest;
    for (int back = 1; back <= span; back++) {
        int idx = (newest - back + GOV_SLOTS) % GOV_SLOTS;
        oldest = idx;
        if (now - g_gov_wall_ns[idx] >= 60ULL * 1000000000ULL) break;
    }
    uint64_t base = g_gov_cpu_ns[oldest];
    double W = cpu > base ? (double)(cpu - base) / 1e9 : 0.0;

    int rb = span < GOV_RATE_LOOKBACK ? span : GOV_RATE_LOOKBACK;
    int ridx = (newest - rb + GOV_SLOTS) % GOV_SLOTS;
    uint64_t rbase = g_gov_cpu_ns[ridx];
    uint64_t rwall = now - g_gov_wall_ns[ridx];
    double R = (cpu > rbase && rwall > 0) ? (double)(cpu - rbase) / (double)rwall : 0.0;
    double Wpred = W + R;

    int zone = g_gov_zone;
    if (zone == 2) {
        if (W < GOV_RED_EXIT_CPU_S) zone = (Wpred >= GOV_SOFT_CPU_S) ? 1 : 0;
    } else {
        if (Wpred >= GOV_HARD_CPU_S) zone = 2;
        else if (Wpred >= GOV_SOFT_CPU_S) zone = 1;
        else if (zone == 1 && Wpred >= GOV_SOFT_CPU_S - 1.0) zone = 1;
        else zone = 0;
    }
    g_gov_zone = zone;

    double duty = 1.0;
    if (zone == 2) {
        duty = GOV_RED_DUTY;
    } else if (zone == 1) {
        duty = 1.0 - ((Wpred - GOV_SOFT_CPU_S) / (GOV_HARD_CPU_S - GOV_SOFT_CPU_S)) * (1.0 - GOV_YELLOW_MIN_DUTY);
        if (duty < GOV_YELLOW_MIN_DUTY) duty = GOV_YELLOW_MIN_DUTY;
    }
    if (now - g_gov_begin_ts < GOV_STARTUP_CAP_NS && duty > 0.5) duty = 0.5;

    int ratio_q16 = 0;
    if (duty < 1.0) {
        float ratio = (float)((1.0 - duty) / duty);
        ratio_q16 = (int)(ratio * 65536.0f);
        if (ratio_q16 <= 0) ratio_q16 = 1;
    }
    atomic_store_explicit(&g_throttle_ratio_q16, ratio_q16, memory_order_release);
    if (ratio_q16 > 0) gov_poke_all_tasks();

    double t = (double)(now - g_gov_begin_ts) / 1e9;
    atomic_store_explicit(&g_gov_pub_zone, zone, memory_order_relaxed);
    atomic_store_explicit(&g_gov_pub_w_ms, (uint64_t)(W * 1000.0), memory_order_relaxed);
    atomic_store_explicit(&g_gov_pub_r_milli, (uint64_t)(R * 1000.0), memory_order_relaxed);
    atomic_store_explicit(&g_gov_pub_t_ms, (uint64_t)(t * 1000.0), memory_order_relaxed);
}

#pragma mark - ISHKernel Implementation

@implementation ISHKernel {
    BOOL _isBooted;
    struct tty *_consoleTTY;
    NSString *_rootPath;
    NSString *_dataPath;
    NSString *_dnsHostPath;
}

+ (ISHKernel *)shared {
    static ISHKernel *instance = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        instance = [[ISHKernel alloc] init];
        g_sharedKernel = instance;
    });
    return instance;
}

- (BOOL)isBooted { return _isBooted; }
- (NSString *)dnsHostPath { return _dnsHostPath; }

+ (BOOL)isAOJITEnabled {
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    if ([defaults objectForKey:AOJITEnabledDefaultsKey] == nil) return YES;
    return [defaults boolForKey:AOJITEnabledDefaultsKey];
}

+ (void)setAOJITEnabled:(BOOL)enabled {
    [NSUserDefaults.standardUserDefaults setBool:enabled forKey:AOJITEnabledDefaultsKey];
    [self applyAOJIT];
}

+ (void)applyAOJIT {
    const char *cmd = [self isAOJITEnabled] ? "on" : "off";
    jit_control(cmd, strlen(cmd));
}

+ (NSString *)aojitStatusReport {
    size_t size = 16384;
    char *buf = malloc(size);
    if (!buf) return @"";
    jit_describe(buf, size);
    NSString *text = [NSString stringWithUTF8String:buf] ?: @"";
    free(buf);
    return text;
}

- (int)bootWithRootPath:(NSString *)rootPath {
    if (_isBooted) return 0;

    install_jit_crash_handler();

    size_t avail = os_proc_available_memory();
    size_t hostPage = (size_t)getpagesize();
    if (avail > 0 && hostPage > 0) {
        long pages = (long)((double)avail * 0.8 / (double)hostPage);
        ish_set_anon_page_limit(pages);
    }

    ish_memory_governor_start();
    agy_start_fork_rate_governor();
    die_handler = embedded_die_handler;
    uname_hostname_override = "antigravity";

    _rootPath = [rootPath copy];
    _dataPath = [rootPath stringByAppendingPathComponent:@"data"];

    int err = mount_root(&fakefs, _dataPath.fileSystemRepresentation);
    if (err < 0) {
        NSLog(@"ISHKernel: mount_root failed: %d", err);
        return err;
    }

    char canonical_data_path[PATH_MAX];
    if (realpath(_dataPath.fileSystemRepresentation, canonical_data_path) != NULL) {
        fakefs_set_rootfs_data_path(canonical_data_path);
    }

    [ISHKernel applyAOJIT];

    err = become_first_process();
    if (err < 0) {
        NSLog(@"ISHKernel: become_first_process failed: %d", err);
        return err;
    }
    current->thread = pthread_self();

    [self createDeviceNodes];
    FsApplyOverlay();

    do_mount(&procfs, "proc", "/proc", "", 0);
    do_mount(&devptsfs, "devpts", "/dev/pts", "", 0);

    [self mountDnsConfig];

    exit_hook = handle_process_exit;
    setenv("ISH_NETLINK_STUB", "1", 0);
    [self setUpUnixSocketPrefix];

    g_fork_max_footprint = agy_compute_fork_ceiling();
    agy_start_pressure_source();
    ish_set_fork_guard(agy_fork_memory_guard);

    tty_drivers[TTY_CONSOLE_MAJOR] = &ish_console_driver;
    set_console_device(TTY_CONSOLE_MAJOR, 1);
    create_stdio("/dev/console", TTY_CONSOLE_MAJOR, 1);

    _isBooted = YES;
    NSLog(@"ISHKernel: booted aarch64 rootfs at %@", _dataPath);
    return 0;
}

- (void)createDeviceNodes {
    generic_mkdirat(AT_PWD, "/dev", 0755);
    generic_mkdirat(AT_PWD, "/dev/pts", 0755);
    for (int i = 1; i <= 7; i++) {
        NSString *p = [NSString stringWithFormat:@"/dev/tty%d", i];
        generic_mknodat(AT_PWD, p.UTF8String, S_IFCHR | 0666, dev_make(TTY_CONSOLE_MAJOR, i));
    }
    generic_mknodat(AT_PWD, "/dev/tty", S_IFCHR | 0666, dev_make(TTY_ALTERNATE_MAJOR, DEV_TTY_MINOR));
    generic_mknodat(AT_PWD, "/dev/console", S_IFCHR | 0666, dev_make(TTY_ALTERNATE_MAJOR, DEV_CONSOLE_MINOR));
    generic_mknodat(AT_PWD, "/dev/ptmx", S_IFCHR | 0666, dev_make(TTY_ALTERNATE_MAJOR, DEV_PTMX_MINOR));
    generic_mknodat(AT_PWD, "/dev/null", S_IFCHR | 0666, dev_make(MEM_MAJOR, DEV_NULL_MINOR));
    generic_mknodat(AT_PWD, "/dev/zero", S_IFCHR | 0666, dev_make(MEM_MAJOR, DEV_ZERO_MINOR));
    generic_mknodat(AT_PWD, "/dev/full", S_IFCHR | 0666, dev_make(MEM_MAJOR, DEV_FULL_MINOR));
    generic_mknodat(AT_PWD, "/dev/random", S_IFCHR | 0666, dev_make(MEM_MAJOR, DEV_RANDOM_MINOR));
    generic_mknodat(AT_PWD, "/dev/urandom", S_IFCHR | 0666, dev_make(MEM_MAJOR, DEV_URANDOM_MINOR));
}

- (void)setUpUnixSocketPrefix {
#if !TARGET_OS_SIMULATOR
    NSString *tempDir = NSTemporaryDirectory();
    if ([tempDir hasPrefix:@"/private/"]) {
        tempDir = [tempDir substringFromIndex:strlen("/private")];
    }
    NSString *prefix = [tempDir stringByAppendingString:@"ishsock"];
    const size_t kSunPathMax = sizeof(((struct sockaddr_un *)0)->sun_path);
    if (prefix.UTF8String && strlen(prefix.UTF8String) + 12 < kSunPathMax) {
        sock_tmp_prefix = strdup(prefix.UTF8String);
    }
#endif
}

- (void)mountDnsConfig {
    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *library = [NSSearchPathForDirectoriesInDomains(NSLibraryDirectory, NSUserDomainMask, YES) firstObject];
    NSString *dnsDir = [library stringByAppendingPathComponent:@"Antigravity/dns"];
    _dnsHostPath = [dnsDir stringByAppendingPathComponent:@"resolv.conf"];

    if (![fm fileExistsAtPath:dnsDir]) {
        [fm createDirectoryAtPath:dnsDir withIntermediateDirectories:YES attributes:nil error:nil];
    }
    if (![fm fileExistsAtPath:_dnsHostPath]) {
        [@"nameserver 8.8.8.8\nnameserver 1.1.1.1\n"
         writeToFile:_dnsHostPath atomically:YES encoding:NSUTF8StringEncoding error:nil];
    }

    int err = fakefs_bind_mount("/etc/resolv.conf", _dnsHostPath.fileSystemRepresentation, false);
    if (err < 0) {
        NSLog(@"ISHKernel: /etc/resolv.conf bind mount failed (%d), using VFS write", err);
        struct task *prev = current;
        current = pid_get_task(1);
        if (current) {
            NSString *seed = [NSString stringWithContentsOfFile:_dnsHostPath encoding:NSUTF8StringEncoding error:nil];
            if (seed) {
                struct fd *fd = generic_open("/etc/resolv.conf", O_WRONLY_ | O_CREAT_ | O_TRUNC_, 0666);
                if (!IS_ERR(fd)) {
                    fd->ops->write(fd, seed.UTF8String, [seed lengthOfBytesUsingEncoding:NSUTF8StringEncoding]);
                    fd_close(fd);
                }
            }
        }
        current = prev;
        return;
    }
    [self configureDns];
}

- (void)refreshDns {
    if (!_dnsHostPath) return;
    [self configureDns];
}

- (void)configureDns {
    if (self.customResolvConfProvider) {
        NSString *custom = self.customResolvConfProvider();
        if (custom.length > 0) {
            [self writeResolvConf:custom];
            return;
        }
    }

    NSMutableString *resolvConf = [NSMutableString new];
    struct __res_state res;
    memset(&res, 0, sizeof(res));
    if (res_ninit(&res) == 0) {
        union res_sockaddr_union servers[NI_MAXSERV];
        int serverCount = res_getservers(&res, servers, NI_MAXSERV);
        for (int i = 0; i < serverCount; i++) {
            if (servers[i].sin.sin_len == 0) continue;
            char addrStr[INET6_ADDRSTRLEN];
            const char *resStr = NULL;
            if (servers[i].sin.sin_family == AF_INET) {
                resStr = inet_ntop(AF_INET, &servers[i].sin.sin_addr, addrStr, sizeof(addrStr));
            } else if (servers[i].sin.sin_family == AF_INET6) {
                resStr = inet_ntop(AF_INET6, &servers[i].sin6.sin6_addr, addrStr, sizeof(addrStr));
            }
            if (resStr != NULL) {
                [resolvConf appendFormat:@"nameserver %s\n", addrStr];
            }
        }
        res_nclose(&res);
    }

    if ([resolvConf rangeOfString:@"nameserver"].location == NSNotFound) {
        [resolvConf appendString:@"nameserver 8.8.8.8\nnameserver 1.1.1.1\n"];
    }
    [self writeResolvConf:resolvConf];
}

- (void)writeResolvConf:(NSString *)content {
    NSData *data = [content dataUsingEncoding:NSUTF8StringEncoding];
    if (![data writeToFile:_dnsHostPath options:NSDataWritingAtomic error:nil]) {
        [data writeToFile:_dnsHostPath options:0 error:nil];
    }
}

- (int)executeCommand:(NSArray<NSString *> *)command {
    if (command.count == 0 || !_isBooted) return -1;

    NSArray<NSString *> *commandCopy = [command copy];
    NSDictionary<NSString *, NSString *> *envCopy = [self.customEnvironment copy];

    dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
        if (become_new_init_child() < 0) return;

        struct tty *tty = pty_open_fake(&ish_pty_driver);
        if (IS_ERR(tty)) return;
        self->_consoleTTY = tty;

        struct winsize_ winsize = {.row = 24, .col = 80, .xpixel = 0, .ypixel = 0};
        tty_set_winsize(tty, winsize);

        NSString *stdioFile = [NSString stringWithFormat:@"/dev/pts/%d", tty->num];
        if (create_stdio(stdioFile.fileSystemRepresentation, TTY_PSEUDO_SLAVE_MAJOR, tty->num) < 0) return;

        char argv[16384];
        size_t pos = 0;
        int exec_argc = 0;
        for (NSString *arg in commandCopy) {
            const char *carg = arg.UTF8String;
            size_t len = strlen(carg) + 1;
            if (pos + len >= sizeof(argv) - 1) break;
            memcpy(argv + pos, carg, len);
            pos += len;
            exec_argc++;
        }
        argv[pos] = '\0';

        char envp_buf[16384];
        size_t envp_pos = 0;
#define KERNEL_ENVP_APPEND(s) do { \
    const char *_s = (s); \
    size_t _len = strlen(_s) + 1; \
    if (envp_pos + _len < sizeof(envp_buf) - 256) { \
        memcpy(envp_buf + envp_pos, _s, _len); \
        envp_pos += _len; \
    } \
} while (0)

        KERNEL_ENVP_APPEND("TERM=xterm-256color");
        KERNEL_ENVP_APPEND("HOME=/root");
        KERNEL_ENVP_APPEND("PATH=/root/.local/bin:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin");
        KERNEL_ENVP_APPEND("LANG=C.UTF-8");
        KERNEL_ENVP_APPEND("CHARSET=UTF-8");
        KERNEL_ENVP_APPEND("ENV=/root/.ashrc");
        KERNEL_ENVP_APPEND("SSL_CERT_FILE=/etc/ssl/certs/ca-certificates.crt");
        KERNEL_ENVP_APPEND("BROWSER=/usr/local/bin/agy-open");
        KERNEL_ENVP_APPEND("GODEBUG=asyncpreemptoff=1");
        KERNEL_ENVP_APPEND("GOMAXPROCS=2");
        KERNEL_ENVP_APPEND("PYTHONMALLOC=malloc");
        KERNEL_ENVP_APPEND("PYTHONDONTWRITEBYTECODE=1");

        {
            NSTimeZone *tz = [NSTimeZone systemTimeZone];
            NSInteger secs = tz.secondsFromGMT;
            NSInteger hrs = secs / 3600;
            NSInteger mins = labs(secs % 3600) / 60;
            NSString *posixTZ = mins != 0
                ? [NSString stringWithFormat:@"TZ=LCL%+ld:%02ld", (long)-hrs, (long)mins]
                : [NSString stringWithFormat:@"TZ=LCL%+ld", (long)-hrs];
            KERNEL_ENVP_APPEND(posixTZ.UTF8String);
        }

        if (envCopy) {
            for (NSString *key in envCopy) {
                NSString *entry = [NSString stringWithFormat:@"%@=%@", key, envCopy[key]];
                KERNEL_ENVP_APPEND(entry.UTF8String);
            }
        }
        envp_buf[envp_pos] = '\0';
#undef KERNEL_ENVP_APPEND

        const char *exec_path = commandCopy[0].UTF8String;
        if (do_execve(exec_path, exec_argc, argv, envp_buf) < 0) return;
        task_start(current);
    });
    return 0;
}

- (void)sendInput:(NSData *)data {
    if (_consoleTTY && data.length > 0) {
        tty_input(_consoleTTY, data.bytes, data.length, false);
    }
}

- (void)sendInputString:(NSString *)input {
    NSData *data = [input dataUsingEncoding:NSUTF8StringEncoding];
    if (data) [self sendInput:data];
}

- (void)setTerminalSize:(int)columns rows:(int)rows {
    if (_consoleTTY && columns > 0 && rows > 0) {
        struct winsize_ ws = {.row = (word_t)rows, .col = (word_t)columns, .xpixel = 0, .ypixel = 0};
        tty_set_winsize(_consoleTTY, ws);
    }
}

- (int)bindMountPath:(NSString *)linuxPath toHostPath:(NSString *)hostPath {
    return [self bindMountPath:linuxPath toHostPath:hostPath readOnly:NO];
}

- (int)bindMountPath:(NSString *)linuxPath toHostPath:(NSString *)hostPath readOnly:(BOOL)readOnly {
    if (!_isBooted) return -1;
    return fakefs_bind_mount(linuxPath.fileSystemRepresentation, hostPath.fileSystemRepresentation, readOnly ? true : false);
}

- (int)bindUnmountPath:(NSString *)linuxPath {
    if (!_isBooted) return -1;
    return fakefs_bind_unmount(linuxPath.fileSystemRepresentation);
}

- (void)beginBackgroundCPUGovernor {
    if (g_gov_timer) return;
    if (!g_gov_queue) {
        g_gov_queue = dispatch_queue_create("io.github.jayvoidba.antigravity.cpugovernor",
            dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL, QOS_CLASS_UTILITY, 0));
    }
    g_gov_head = 0;
    g_gov_count = 0;
    g_gov_zone = 0;
    g_gov_begin_ts = clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW);
    ish_set_timer_tick_hook(ish_throttle_trampoline);

    dispatch_source_t timer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, g_gov_queue);
    dispatch_source_set_timer(timer, dispatch_time(DISPATCH_TIME_NOW, 0), GOV_CADENCE_NS, 50ULL * 1000000ULL);
    dispatch_source_set_event_handler(timer, ^{ gov_tick(); });
    dispatch_source_set_cancel_handler(timer, ^{
        atomic_store_explicit(&g_throttle_ratio_q16, 0, memory_order_release);
    });
    g_gov_timer = timer;
    atomic_store_explicit(&g_gov_pub_zone, 0, memory_order_relaxed);
    atomic_store_explicit(&g_gov_pub_running, 1, memory_order_relaxed);
    dispatch_resume(timer);
}

- (void)endBackgroundCPUGovernor {
    if (!g_gov_timer) return;
    dispatch_source_cancel(g_gov_timer);
    g_gov_timer = nil;
    atomic_store_explicit(&g_gov_pub_running, 0, memory_order_relaxed);
}

- (NSDictionary<NSString *, id> *)backgroundCPUGovernorStatus {
    int zone = atomic_load_explicit(&g_gov_pub_zone, memory_order_relaxed);
    return @{
        @"running": @(atomic_load_explicit(&g_gov_pub_running, memory_order_relaxed) != 0),
        @"zone": @(gov_zone_name(zone)),
        @"windowCPU": @((double)atomic_load_explicit(&g_gov_pub_w_ms, memory_order_relaxed) / 1000.0),
        @"rate": @((double)atomic_load_explicit(&g_gov_pub_r_milli, memory_order_relaxed) / 1000.0),
        @"secondsInBackground": @((double)atomic_load_explicit(&g_gov_pub_t_ms, memory_order_relaxed) / 1000.0),
    };
}

- (void)getGuestProcessCount:(int *)processCount anonBytes:(int64_t *)anonBytes {
    if (anonBytes) *anonBytes = (int64_t)atomic_load(&anon_page_count) << PAGE_BITS;
    if (!processCount) return;
    *processCount = -1;
    if (!_isBooted) { *processCount = 0; return; }
    if (trylock(&pids_lock) != 0) return;
    int n = 0;
    for (int i = 1; i < MAX_PID; i++) {
        struct pid *pid = pid_get(i);
        if (pid != NULL && pid->task != NULL) n++;
    }
    unlock(&pids_lock);
    *processCount = n;
}

@end

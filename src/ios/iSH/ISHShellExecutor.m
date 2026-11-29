//
//  ISHShellExecutor.m
//  Antigravity for iOS — One-shot & streaming shell executor in iSH-ARM64
//  Adapted from OpenMinis/OpenMinis (GPL-3.0).
//

#import "ISHShellExecutor.h"
#import "ISHKernel.h"
#import "ISHProcessArguments.h"

#include <poll.h>
#include <stdatomic.h>
#include <fcntl.h>
#include <unistd.h>
#include <errno.h>
#include <sys/ioctl.h>
#include "ish/kernel/init.h"
#include "ish/kernel/calls.h"
#include "ish/kernel/task.h"
#include "ish/kernel/signal.h"
#include "ish/kernel/fs.h"
#include "ish/fs/devices.h"
#include "ish/fs/real.h"

static const NSTimeInterval kReaderMaxLifetime = 3600.0;
static const NSTimeInterval kSweepInterval = 60.0;
static const NSTimeInterval kStaleAge = 7200.0;

@interface ISHShellExecutionResult ()
@property (nonatomic, readwrite) int exitCode;
@property (nonatomic, readwrite) int pid;
@property (nonatomic, readwrite) ISHShellExecutorError error;
@property (nonatomic, readwrite, copy) NSString *output;
@property (nonatomic, readwrite, copy) NSString *errorOutput;
@property (nonatomic, readwrite) NSTimeInterval duration;
@end

@implementation ISHShellExecutionResult
@end

@interface ISHShellExecutionContext : NSObject {
    int _stdoutPipe[2];
    int _stderrPipe[2];
    int _exitPipe[2];
    _Atomic int32_t _liveReaders;
}
@property (nonatomic) int guestPid;
@property (nonatomic) NSDate *startTime;
@property (nonatomic, copy) ISHShellLineCallback lineCallback;
@property (nonatomic, copy) ISHShellCompletionCallback completion;
@property (nonatomic) NSMutableString *stdoutBuffer;
@property (nonatomic) NSMutableString *stderrBuffer;
@property (nonatomic, strong, readonly) dispatch_group_t readers;
@property (nonatomic) ISHShellExecutionResult *result;
@property (atomic) BOOL isCompleted;
@property (atomic) BOOL didFinalize;
@property (atomic) BOOL isDraining;

- (int *)stdoutPipe;
- (int *)stderrPipe;
- (int *)exitPipe;
- (int32_t)liveReaders;
- (void)retainReader;
- (int32_t)releaseReader;
- (BOOL)closePipesIfNoReaders;
- (void)wakeReaders;
- (void)cleanup;
@end

@implementation ISHShellExecutionContext

- (int *)stdoutPipe { return _stdoutPipe; }
- (int *)stderrPipe { return _stderrPipe; }
- (int *)exitPipe { return _exitPipe; }

- (instancetype)init {
    if ((self = [super init])) {
        _stdoutBuffer = [NSMutableString string];
        _stderrBuffer = [NSMutableString string];
        _stdoutPipe[0] = _stdoutPipe[1] = -1;
        _stderrPipe[0] = _stderrPipe[1] = -1;
        _exitPipe[0] = _exitPipe[1] = -1;
        _readers = dispatch_group_create();
        atomic_init(&_liveReaders, 0);
        _result = [[ISHShellExecutionResult alloc] init];
        _result.error = ISHShellExecutorErrorNone;
    }
    return self;
}

- (int32_t)liveReaders { return atomic_load_explicit(&_liveReaders, memory_order_relaxed); }
- (void)retainReader { atomic_fetch_add_explicit(&_liveReaders, 1, memory_order_relaxed); }
- (int32_t)releaseReader { return atomic_fetch_sub_explicit(&_liveReaders, 1, memory_order_acq_rel) - 1; }

- (BOOL)closePipesIfNoReaders {
    if (self.liveReaders > 0) return NO;
    @synchronized(self) {
        if (_stdoutPipe[0] >= 0) close(_stdoutPipe[0]);
        if (_stdoutPipe[1] >= 0) close(_stdoutPipe[1]);
        if (_stderrPipe[0] >= 0) close(_stderrPipe[0]);
        if (_stderrPipe[1] >= 0) close(_stderrPipe[1]);
        if (_exitPipe[0] >= 0) close(_exitPipe[0]);
        if (_exitPipe[1] >= 0) close(_exitPipe[1]);
        _stdoutPipe[0] = _stdoutPipe[1] = -1;
        _stderrPipe[0] = _stderrPipe[1] = -1;
        _exitPipe[0] = _exitPipe[1] = -1;
    }
    return YES;
}

- (void)wakeReaders {
    // Closing the writer wakes both poll calls. Neither reader consumes the signal.
    @synchronized(self) {
        if (_exitPipe[1] >= 0) {
            close(_exitPipe[1]);
            _exitPipe[1] = -1;
        }
    }
}

- (void)cleanup {
    self.isCompleted = YES;
    [self closePipesIfNoReaders];
}

- (void)dealloc {
    [self closePipesIfNoReaders];
}

@end

@implementation ISHShellExecutor

static NSMutableDictionary<NSNumber *, ISHShellExecutionContext *> *_activeExecutions;
static dispatch_queue_t _readerQueue;
static dispatch_source_t _sweepTimer;
static _Atomic int32_t _globalLiveReaders = 0;
static _Atomic int32_t _sweptContexts = 0;

+ (void)initialize {
    if (self == [ISHShellExecutor class]) {
        _activeExecutions = [NSMutableDictionary dictionary];
        _readerQueue = dispatch_queue_create("io.github.jayvoidba.antigravity.shellexec.reader",
                                             DISPATCH_QUEUE_CONCURRENT);
        [[NSNotificationCenter defaultCenter] addObserver:self
                                                 selector:@selector(processDidExit:)
                                                     name:ISHProcessExitedNotification
                                                   object:nil];
        [self startSweeper];
    }
}

+ (void)startSweeper {
    _sweepTimer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0,
                                         dispatch_get_global_queue(QOS_CLASS_UTILITY, 0));
    dispatch_source_set_timer(_sweepTimer,
                              dispatch_time(DISPATCH_TIME_NOW, (int64_t)(kSweepInterval * NSEC_PER_SEC)),
                              (uint64_t)(kSweepInterval * NSEC_PER_SEC),
                              (uint64_t)(5 * NSEC_PER_SEC));
    dispatch_source_set_event_handler(_sweepTimer, ^{ [self sweepStaleContexts]; });
    dispatch_resume(_sweepTimer);
}

+ (void)sweepStaleContexts {
    NSMutableArray<ISHShellExecutionContext *> *stale = [NSMutableArray array];
    @synchronized(_activeExecutions) {
        for (NSNumber *key in _activeExecutions) {
            ISHShellExecutionContext *ctx = _activeExecutions[key];
            if (-[ctx.startTime timeIntervalSinceNow] > kStaleAge) {
                [stale addObject:ctx];
            }
        }
    }
    for (ISHShellExecutionContext *ctx in stale) {
        atomic_fetch_add_explicit(&_sweptContexts, 1, memory_order_relaxed);
        [self finalizeContext:ctx exitCode:-1 error:ISHShellExecutorErrorTimeout];
    }
}

+ (NSString *)leakGuardStatus {
    NSUInteger active;
    @synchronized(_activeExecutions) { active = _activeExecutions.count; }
    return [NSString stringWithFormat:@"activeExecutions=%lu liveReaders=%d sweptContexts=%d",
            (unsigned long)active,
            atomic_load_explicit(&_globalLiveReaders, memory_order_relaxed),
            atomic_load_explicit(&_sweptContexts, memory_order_relaxed)];
}

+ (int)executeCommand:(NSString *)command
         lineCallback:(ISHShellLineCallback)lineCallback
           completion:(ISHShellCompletionCallback)completion {
    return [self executeCommand:command environment:nil lineCallback:lineCallback completion:completion];
}

+ (int)executeCommand:(NSString *)command
          environment:(NSDictionary<NSString *, NSString *> *)environment
         lineCallback:(ISHShellLineCallback)lineCallback
           completion:(ISHShellCompletionCallback)completion {
    NSString *normalized = [command hasSuffix:@"\n"] ? command : [command stringByAppendingString:@"\n"];
    return [self executeExecutable:@"/bin/sh"
                         arguments:@[@"-c", normalized]
                       environment:environment
                         stdinData:nil
                      lineCallback:lineCallback
                        completion:completion];
}

+ (int)executeExecutable:(NSString *)executable
               arguments:(NSArray<NSString *> *)arguments
             environment:(NSDictionary<NSString *, NSString *> *)environment
               stdinData:(NSData *)stdinData
            lineCallback:(ISHShellLineCallback)lineCallback
              completion:(ISHShellCompletionCallback)completion {
    if (!ISHKernel.shared.isBooted) {
        return ISHShellExecutorErrorProcessCreationFailed;
    }

    NSMutableArray<NSString *> *fullArgs = [NSMutableArray arrayWithObject:executable];
    if (arguments) [fullArgs addObjectsFromArray:arguments];
    NSData *argv = ISHPackProcessArguments(fullArgs);
    if (!argv) return ISHShellExecutorErrorExecFailed;

    ISHShellExecutionContext *ctx = [[ISHShellExecutionContext alloc] init];
    ctx.lineCallback = lineCallback;
    ctx.completion = completion;
    ctx.startTime = [NSDate date];

    if (pipe([ctx stdoutPipe]) < 0 || pipe([ctx stderrPipe]) < 0 || pipe([ctx exitPipe]) < 0) {
        [ctx cleanup];
        return ISHShellExecutorErrorProcessCreationFailed;
    }
    fcntl([ctx stdoutPipe][0], F_SETFL, O_NONBLOCK);
    fcntl([ctx stderrPipe][0], F_SETFL, O_NONBLOCK);

    struct task *saved_current = current;
    if (become_new_init_child() < 0) {
        current = saved_current;
        [ctx cleanup];
        return ISHShellExecutorErrorProcessCreationFailed;
    }
    struct task *task = current;

    int stdinPipe[2] = {-1, -1};
    if (stdinData && pipe(stdinPipe) < 0) {
        current = saved_current;
        [ctx cleanup];
        return ISHShellExecutorErrorProcessCreationFailed;
    }

    struct fd *stdin_fd = adhoc_fd_create(&realfs_fdops);
    if (stdin_fd) {
        int real_fd = stdinData ? dup(stdinPipe[0]) : open("/dev/null", O_RDONLY);
        if (real_fd < 0) {
            if (stdinData) { close(stdinPipe[0]); close(stdinPipe[1]); }
            current = saved_current;
            [ctx cleanup];
            return ISHShellExecutorErrorProcessCreationFailed;
        }
        stdin_fd->real_fd = real_fd;
        task->files->files[0] = stdin_fd;
    }
    if (stdinData) { close(stdinPipe[0]); stdinPipe[0] = -1; }

    struct fd *stdout_fd = adhoc_fd_create(&realfs_fdops);
    if (stdout_fd) {
        stdout_fd->real_fd = dup([ctx stdoutPipe][1]);
        task->files->files[1] = stdout_fd;
    }
    struct fd *stderr_fd = adhoc_fd_create(&realfs_fdops);
    if (stderr_fd) {
        stderr_fd->real_fd = dup([ctx stderrPipe][1]);
        task->files->files[2] = stderr_fd;
    }

    close([ctx stdoutPipe][1]);
    close([ctx stderrPipe][1]);
    [ctx stdoutPipe][1] = -1;
    [ctx stderrPipe][1] = -1;

    char envp_buf[16384];
    size_t envp_pos = 0;
#define ENVP_APPEND(s) do { \
    const char *_s = (s); \
    size_t _len = strlen(_s) + 1; \
    if (envp_pos + _len < sizeof(envp_buf) - 256) { \
        memcpy(envp_buf + envp_pos, _s, _len); \
        envp_pos += _len; \
    } \
} while (0)

    ENVP_APPEND("TERM=xterm-256color");
    ENVP_APPEND("HOME=/root");
    ENVP_APPEND("PATH=/root/.local/bin:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin");
    ENVP_APPEND("LANG=C.UTF-8");
    ENVP_APPEND("CHARSET=UTF-8");
    ENVP_APPEND("SSL_CERT_FILE=/etc/ssl/certs/ca-certificates.crt");
    ENVP_APPEND("BROWSER=/usr/local/bin/agy-open");
    ENVP_APPEND("GODEBUG=asyncpreemptoff=1");
    ENVP_APPEND("GOMAXPROCS=2");
    ENVP_APPEND("NO_COLOR=1");
    ENVP_APPEND("PYTHONMALLOC=malloc");
    ENVP_APPEND("PYTHONDONTWRITEBYTECODE=1");

    NSDictionary<NSString *, NSString *> *kernelEnv = ISHKernel.shared.customEnvironment;
    NSMutableDictionary<NSString *, NSString *> *merged = [NSMutableDictionary dictionary];
    if (kernelEnv) [merged addEntriesFromDictionary:kernelEnv];
    if (environment) [merged addEntriesFromDictionary:environment];
    for (NSString *key in merged) {
        NSString *entry = [NSString stringWithFormat:@"%@=%@", key, merged[key]];
        ENVP_APPEND(entry.UTF8String);
    }
    envp_buf[envp_pos] = '\0';
#undef ENVP_APPEND

    int err = do_execve(executable.UTF8String, fullArgs.count, argv.bytes, envp_buf);
    if (err < 0) {
        if (stdinPipe[1] >= 0) close(stdinPipe[1]);
        current = saved_current;
        [ctx cleanup];
        return ISHShellExecutorErrorExecFailed;
    }

    ctx.guestPid = task->pid;
    ctx.result.pid = ctx.guestPid;

    // Register the context and both readers before a fast command can exit.
    @synchronized(_activeExecutions) {
        _activeExecutions[@(ctx.guestPid)] = ctx;
    }
    [self startReaderForPipe:[ctx stdoutPipe][0] context:ctx isStdErr:NO];
    [self startReaderForPipe:[ctx stderrPipe][0] context:ctx isStdErr:YES];
    task_start(task);
    current = saved_current;

    if (stdinData && stdinPipe[1] >= 0) {
        NSData *copyData = [stdinData copy];
        int writeFd = stdinPipe[1];
        dispatch_async(_readerQueue, ^{
            const uint8_t *bytes = copyData.bytes;
            size_t remaining = copyData.length;
            while (remaining > 0) {
                ssize_t w = write(writeFd, bytes, remaining);
                if (w <= 0) break;
                bytes += w;
                remaining -= (size_t)w;
            }
            close(writeFd);
        });
    }

    return ctx.guestPid;
}

+ (ISHShellExecutionResult *)executeCommandSync:(NSString *)command
                                        timeout:(NSTimeInterval)timeout
                                   lineCallback:(ISHShellLineCallback)lineCallback {
    dispatch_semaphore_t sem = dispatch_semaphore_create(0);
    __block ISHShellExecutionResult *result = nil;

    int pid = [self executeCommand:command
                      lineCallback:lineCallback
                        completion:^(ISHShellExecutionResult *res) {
        result = res;
        dispatch_semaphore_signal(sem);
    }];
    if (pid < 0) {
        result = [[ISHShellExecutionResult alloc] init];
        result.error = (ISHShellExecutorError)pid;
        result.exitCode = -1;
        return result;
    }

    dispatch_time_t waitTime = timeout > 0
        ? dispatch_time(DISPATCH_TIME_NOW, (int64_t)(timeout * NSEC_PER_SEC))
        : DISPATCH_TIME_FOREVER;
    if (dispatch_semaphore_wait(sem, waitTime) != 0) {
        [self killProcessGroup:pid];
        ISHShellExecutionContext *timedOutCtx = nil;
        @synchronized(_activeExecutions) { timedOutCtx = _activeExecutions[@(pid)]; }
        [self finalizeTimedOutPid:pid];
        if (timedOutCtx.result) {
            result = timedOutCtx.result;
        } else {
            result = [[ISHShellExecutionResult alloc] init];
            result.error = ISHShellExecutorErrorTimeout;
            result.pid = pid;
            result.exitCode = -1;
            result.output = @"";
            result.errorOutput = @"";
        }
    }
    return result;
}

+ (BOOL)killProcess:(int)pid withSignal:(int)signal {
    struct siginfo_ info = SIGINFO_NIL;
    lock(&pids_lock);
    struct task *task = pid_get_task((dword_t)pid);
    if (task) send_signal(task, signal, info);
    unlock(&pids_lock);
    return task != NULL;
}

static BOOL isDescendantOf(struct task *t, pid_t_ rootPid) {
    int hops = 0;
    while (t != NULL && hops < MAX_PID) {
        if (t->pid == rootPid) return YES;
        struct task *parent = t->parent;
        if (parent == NULL) return NO;
        pid_t_ ppid = parent->pid;
        if (ppid == 0 || ppid >= MAX_PID) return NO;
        if (pid_get_task((dword_t)ppid) != parent) return NO;
        t = parent;
        hops++;
    }
    return NO;
}

+ (void)killProcessGroup:(int)pid {
    if (pid <= 1) return;
    struct siginfo_ info = SIGINFO_NIL;
    lock(&pids_lock);
    struct task *rootTask = pid_get_task((dword_t)pid);
    pid_t_ pgid = rootTask && rootTask->group ? rootTask->group->pgid : 0;
    if (rootTask) {
        for (int i = 2; i < MAX_PID; i++) {
            struct task *t = pid_get_task(i);
            if (!t) continue;
            BOOL byPgid = (pgid != 0 && t->group != NULL && t->group->pgid == pgid);
            if (byPgid || isDescendantOf(t, (pid_t_)pid)) {
                send_signal(t, SIGTERM_, info);
            }
        }
    }
    unlock(&pids_lock);
    if (!rootTask) return;

    struct task *capturedRoot = rootTask;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 200 * NSEC_PER_MSEC), dispatch_get_global_queue(0, 0), ^{
        lock(&pids_lock);
        if (pid_get_task((dword_t)pid) != capturedRoot) { unlock(&pids_lock); return; }
        for (int i = 2; i < MAX_PID; i++) {
            struct task *t = pid_get_task(i);
            if (!t) continue;
            BOOL byPgid = (pgid != 0 && t->group != NULL && t->group->pgid == pgid);
            if (byPgid || isDescendantOf(t, (pid_t_)pid)) {
                send_signal(t, SIGKILL_, info);
            }
        }
        unlock(&pids_lock);
    });
}

+ (void)finalizeContext:(ISHShellExecutionContext *)ctx exitCode:(int)exitCode error:(ISHShellExecutorError)error {
    if (!ctx) return;
    @synchronized(ctx) {
        if (ctx.didFinalize) return;
        ctx.didFinalize = YES;
    }
    ctx.isCompleted = YES;
    [ctx wakeReaders];
    ctx.result.exitCode = exitCode;
    ctx.result.error = error;
    ctx.result.duration = -[ctx.startTime timeIntervalSinceNow];

    NSString *outCopy, *errCopy;
    @synchronized(ctx.stdoutBuffer) { outCopy = [ctx.stdoutBuffer copy]; }
    @synchronized(ctx.stderrBuffer) { errCopy = [ctx.stderrBuffer copy]; }
    ctx.result.output = outCopy ?: @"";
    ctx.result.errorOutput = errCopy ?: @"";

    @synchronized(_activeExecutions) {
        [_activeExecutions removeObjectForKey:@(ctx.guestPid)];
    }
    [ctx closePipesIfNoReaders];

    if (ctx.completion) ctx.completion(ctx.result);
}

+ (void)finalizeTimedOutPid:(int)pid {
    ISHShellExecutionContext *ctx = nil;
    @synchronized(_activeExecutions) { ctx = _activeExecutions[@(pid)]; }
    if (!ctx) return;
    [self finalizeContext:ctx exitCode:-1 error:ISHShellExecutorErrorTimeout];
}

static int decodeWaitStatus(int status) {
    if (status < 0) return status;
    int low = status & 0x7f;
    if (low == 0) return (status >> 8) & 0xff;
    if (low == 0x7f) return 128 + ((status >> 8) & 0xff);
    return 128 + low;
}

+ (void)processDidExit:(NSNotification *)notification {
    int pid = [notification.userInfo[@"pid"] intValue];
    int exitCode = decodeWaitStatus([notification.userInfo[@"code"] intValue]);
    ISHShellExecutionContext *ctx = nil;
    @synchronized(_activeExecutions) { ctx = _activeExecutions[@(pid)]; }
    if (!ctx || ctx.didFinalize) return;

    ctx.isDraining = YES;
    [ctx wakeReaders];
    dispatch_group_notify(ctx.readers, dispatch_get_main_queue(), ^{
        [self finalizeContext:ctx exitCode:exitCode error:ISHShellExecutorErrorNone];
    });
}

+ (void)startReaderForPipe:(int)fd context:(ISHShellExecutionContext *)ctx isStdErr:(BOOL)isStdErr {
    [ctx retainReader];
    atomic_fetch_add_explicit(&_globalLiveReaders, 1, memory_order_relaxed);
    dispatch_group_async(ctx.readers, _readerQueue, ^{
        @try {
            [self readPipe:fd context:ctx isStdErr:isStdErr];
        } @finally {
            atomic_fetch_sub_explicit(&_globalLiveReaders, 1, memory_order_relaxed);
            int32_t rem = [ctx releaseReader];
            if (rem <= 0 && ctx.isCompleted) [ctx closePipesIfNoReaders];
        }
    });
}

+ (void)readPipe:(int)fd context:(ISHShellExecutionContext *)ctx isStdErr:(BOOL)isStdErr {
    char buffer[4096];
    NSMutableData *pending = [NSMutableData data];
    NSMutableString *lineBuffer = [NSMutableString string];
    NSMutableString *outputBuffer = isStdErr ? ctx.stderrBuffer : ctx.stdoutBuffer;
    struct pollfd pipes[] = {
        { .fd = fd, .events = POLLIN },
        { .fd = [ctx exitPipe][0], .events = POLLIN },
    };
    NSProcessInfo *processInfo = NSProcessInfo.processInfo;
    NSTimeInterval deadline = processInfo.systemUptime + kReaderMaxLifetime;
    int bytesAfterExit = -1;

    while (!ctx.isCompleted) {
        BOOL draining = ctx.isDraining;
        if (draining && bytesAfterExit < 0) {
            // A descendant can keep the pipe open. Read only what is queued at exit.
            if (ioctl(fd, FIONREAD, &bytesAfterExit) < 0) {
                if (errno == EINTR) continue;
                break;
            }
        }
        if (bytesAfterExit == 0) break;
        if (!draining) {
            NSTimeInterval remaining = deadline - processInfo.systemUptime;
            if (remaining <= 0) break;
            int ready = poll(pipes, 2, (int)(remaining * 1000) + 1);
            if (ready < 0 && errno == EINTR) continue;
            if (ready <= 0) break;
            if (pipes[1].revents) continue;
            if (!(pipes[0].revents & POLLIN)) break;
        }

        size_t readSize = draining ? MIN(sizeof(buffer), (size_t)bytesAfterExit) : sizeof(buffer);
        ssize_t n = read(fd, buffer, readSize);
        if (n > 0) {
            if (draining) bytesAfterExit -= (int)n;
            [pending appendBytes:buffer length:(NSUInteger)n];
            NSString *decoded = [[NSString alloc] initWithData:pending encoding:NSUTF8StringEncoding];
            if (decoded) {
                [pending setLength:0];
                [lineBuffer appendString:decoded];
                [self drainLines:lineBuffer context:ctx outputBuffer:outputBuffer isStdErr:isStdErr];
            } else if (pending.length > 8192) {
                NSString *fallback = [[NSString alloc] initWithData:pending encoding:NSISOLatin1StringEncoding] ?: @"";
                [pending setLength:0];
                [lineBuffer appendString:fallback];
                [self drainLines:lineBuffer context:ctx outputBuffer:outputBuffer isStdErr:isStdErr];
            }
        } else if (n == 0) {
            break;
        } else if (errno != EINTR && (draining || (errno != EAGAIN && errno != EWOULDBLOCK))) {
            break;
        }
    }

    if (pending.length > 0) {
        NSString *tail = [[NSString alloc] initWithData:pending encoding:NSUTF8StringEncoding]
            ?: [[NSString alloc] initWithData:pending encoding:NSISOLatin1StringEncoding]
            ?: @"";
        [lineBuffer appendString:tail];
    }
    if (lineBuffer.length > 0) {
        @synchronized(outputBuffer) { [outputBuffer appendString:lineBuffer]; }
        if (ctx.lineCallback) {
            NSString *finalLine = [lineBuffer copy];
            dispatch_async(dispatch_get_main_queue(), ^{ ctx.lineCallback(finalLine, isStdErr); });
        }
    }
}

+ (void)drainLines:(NSMutableString *)lineBuffer
           context:(ISHShellExecutionContext *)ctx
      outputBuffer:(NSMutableString *)outputBuffer
          isStdErr:(BOOL)isStdErr {
    while (YES) {
        NSRange nl = [lineBuffer rangeOfString:@"\n"];
        if (nl.location == NSNotFound) break;
        NSString *line = [lineBuffer substringToIndex:nl.location];
        [lineBuffer deleteCharactersInRange:NSMakeRange(0, nl.location + 1)];
        @synchronized(outputBuffer) {
            [outputBuffer appendString:line];
            [outputBuffer appendString:@"\n"];
        }
        if (ctx.lineCallback) {
            dispatch_async(dispatch_get_main_queue(), ^{ ctx.lineCallback(line, isStdErr); });
        }
    }
}

@end

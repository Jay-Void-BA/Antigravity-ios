//
//  ISHInteractiveProcess.m
//  Antigravity for iOS — Bidirectional long-lived guest process runner (GPL-3.0)
//

#import "ISHInteractiveProcess.h"
#import "ISHKernel.h"
#import "ISHShellExecutor.h"

#include <poll.h>
#include <fcntl.h>
#include <unistd.h>
#include <errno.h>
#include <stdatomic.h>
#include "ish/kernel/init.h"
#include "ish/kernel/calls.h"
#include "ish/kernel/task.h"
#include "ish/kernel/signal.h"
#include "ish/kernel/fs.h"
#include "ish/fs/devices.h"
#include "ish/fs/real.h"

@implementation ISHInteractiveProcess {
    int _pid;
    int _stdinWriteFd;
    int _stdoutReadFd;
    int _stderrReadFd;
    _Atomic BOOL _running;
    _Atomic BOOL _stopped;
    _Atomic int32_t _liveReaders;
    dispatch_queue_t _writeQueue;
    dispatch_queue_t _readerQueue;
    ISHInteractiveLineCallback _lineCallback;
    ISHInteractiveExitCallback _exitCallback;
    id _exitObserver;
}

- (instancetype)init {
    if ((self = [super init])) {
        _pid = -1;
        _stdinWriteFd = -1;
        _stdoutReadFd = -1;
        _stderrReadFd = -1;
        atomic_init(&_running, NO);
        atomic_init(&_stopped, NO);
        atomic_init(&_liveReaders, 0);
        _writeQueue = dispatch_queue_create("io.github.jayvoidba.antigravity.interactive.write", DISPATCH_QUEUE_SERIAL);
        _readerQueue = dispatch_queue_create("io.github.jayvoidba.antigravity.interactive.read", DISPATCH_QUEUE_CONCURRENT);
    }
    return self;
}

- (void)dealloc {
    [self terminate];
}

- (int)pid { return _pid; }
- (BOOL)isRunning { return atomic_load_explicit(&_running, memory_order_acquire); }

- (BOOL)startWithExecutable:(NSString *)executable
                  arguments:(NSArray<NSString *> *)arguments
           workingDirectory:(NSString *)workingDirectory
                environment:(NSDictionary<NSString *, NSString *> *)environment
               lineCallback:(ISHInteractiveLineCallback)lineCallback
               exitCallback:(ISHInteractiveExitCallback)exitCallback {
    if (!ISHKernel.shared.isBooted || self.isRunning) {
        return NO;
    }

    int inPipe[2] = {-1, -1};
    int outPipe[2] = {-1, -1};
    int errPipe[2] = {-1, -1};
    if (pipe(inPipe) < 0 || pipe(outPipe) < 0 || pipe(errPipe) < 0) {
        if (inPipe[0] >= 0) close(inPipe[0]);
        if (inPipe[1] >= 0) close(inPipe[1]);
        if (outPipe[0] >= 0) close(outPipe[0]);
        if (outPipe[1] >= 0) close(outPipe[1]);
        if (errPipe[0] >= 0) close(errPipe[0]);
        if (errPipe[1] >= 0) close(errPipe[1]);
        return NO;
    }

    fcntl(outPipe[0], F_SETFL, O_NONBLOCK);
    fcntl(errPipe[0], F_SETFL, O_NONBLOCK);

    struct task *saved_current = current;
    if (become_new_init_child() < 0) {
        current = saved_current;
        close(inPipe[0]); close(inPipe[1]);
        close(outPipe[0]); close(outPipe[1]);
        close(errPipe[0]); close(errPipe[1]);
        return NO;
    }
    struct task *task = current;

    struct fd *stdin_fd = adhoc_fd_create(&realfs_fdops);
    struct fd *stdout_fd = adhoc_fd_create(&realfs_fdops);
    struct fd *stderr_fd = adhoc_fd_create(&realfs_fdops);
    if (!stdin_fd || !stdout_fd || !stderr_fd) {
        current = saved_current;
        close(inPipe[0]); close(inPipe[1]);
        close(outPipe[0]); close(outPipe[1]);
        close(errPipe[0]); close(errPipe[1]);
        return NO;
    }

    stdin_fd->real_fd = dup(inPipe[0]);
    stdout_fd->real_fd = dup(outPipe[1]);
    stderr_fd->real_fd = dup(errPipe[1]);
    task->files->files[0] = stdin_fd;
    task->files->files[1] = stdout_fd;
    task->files->files[2] = stderr_fd;

    // Close child ends in host process; keep inPipe[1], outPipe[0], errPipe[0].
    close(inPipe[0]);
    close(outPipe[1]);
    close(errPipe[1]);

    // Build exec target: when workingDirectory is specified, wrap with /bin/sh -c 'cd "$1" && shift && exec "$@"'
    // so `exec` replaces sh in the exact same PID while respecting cwd cleanly.
    NSString *launchExec = executable;
    NSMutableArray<NSString *> *launchArgs = [NSMutableArray array];
    if (workingDirectory.length > 0) {
        launchExec = @"/bin/sh";
        [launchArgs addObjectsFromArray:@[
            @"/bin/sh", @"-c", @"mkdir -p \"$1\" 2>/dev/null; cd \"$1\" && shift && exec \"$@\"",
            @"--", workingDirectory, executable
        ]];
        if (arguments) [launchArgs addObjectsFromArray:arguments];
    } else {
        [launchArgs addObject:executable];
        if (arguments) [launchArgs addObjectsFromArray:arguments];
    }

    char argv_buf[32768];
    size_t pos = 0;
    int exec_argc = 0;
    for (NSString *arg in launchArgs) {
        const char *s = arg.UTF8String;
        size_t len = strlen(s) + 1;
        if (pos + len >= sizeof(argv_buf) - 1) {
            current = saved_current;
            close(inPipe[1]); close(outPipe[0]); close(errPipe[0]);
            return NO;
        }
        memcpy(argv_buf + pos, s, len);
        pos += len;
        exec_argc++;
    }
    argv_buf[pos] = '\0';

    char envp_buf[16384];
    size_t envp_pos = 0;
#define INTERACTIVE_ENV_APPEND(s) do { \
    const char *_s = (s); \
    size_t _len = strlen(_s) + 1; \
    if (envp_pos + _len < sizeof(envp_buf) - 256) { \
        memcpy(envp_buf + envp_pos, _s, _len); \
        envp_pos += _len; \
    } \
} while (0)

    INTERACTIVE_ENV_APPEND("TERM=xterm-256color");
    INTERACTIVE_ENV_APPEND("HOME=/root");
    INTERACTIVE_ENV_APPEND("PATH=/root/.local/bin:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin");
    INTERACTIVE_ENV_APPEND("LANG=C.UTF-8");
    INTERACTIVE_ENV_APPEND("CHARSET=UTF-8");
    INTERACTIVE_ENV_APPEND("SSL_CERT_FILE=/etc/ssl/certs/ca-certificates.crt");
    INTERACTIVE_ENV_APPEND("BROWSER=/usr/local/bin/agy-open");
    INTERACTIVE_ENV_APPEND("GODEBUG=asyncpreemptoff=1");
    INTERACTIVE_ENV_APPEND("GOMAXPROCS=2");
    INTERACTIVE_ENV_APPEND("NO_COLOR=1");

    NSMutableDictionary<NSString *, NSString *> *merged = [NSMutableDictionary dictionary];
    if (ISHKernel.shared.customEnvironment) [merged addEntriesFromDictionary:ISHKernel.shared.customEnvironment];
    if (environment) [merged addEntriesFromDictionary:environment];
    for (NSString *key in merged) {
        NSString *entry = [NSString stringWithFormat:@"%@=%@", key, merged[key]];
        INTERACTIVE_ENV_APPEND(entry.UTF8String);
    }
    envp_buf[envp_pos] = '\0';
#undef INTERACTIVE_ENV_APPEND

    int err = do_execve(launchExec.UTF8String, exec_argc, argv_buf, envp_buf);
    if (err < 0) {
        current = saved_current;
        close(inPipe[1]); close(outPipe[0]); close(errPipe[0]);
        NSLog(@"ISHInteractiveProcess: do_execve(%@) failed: %d", launchExec, err);
        return NO;
    }

    _pid = task->pid;
    _stdinWriteFd = inPipe[1];
    _stdoutReadFd = outPipe[0];
    _stderrReadFd = errPipe[0];
    _lineCallback = [lineCallback copy];
    _exitCallback = [exitCallback copy];
    atomic_store_explicit(&_stopped, NO, memory_order_release);
    atomic_store_explicit(&_running, YES, memory_order_release);

    __weak typeof(self) weakSelf = self;
    int targetPid = _pid;
    _exitObserver = [[NSNotificationCenter defaultCenter]
        addObserverForName:ISHProcessExitedNotification
                    object:nil
                     queue:nil
                usingBlock:^(NSNotification *note) {
        int exitedPid = [note.userInfo[@"pid"] intValue];
        if (exitedPid != targetPid) return;
        int raw = [note.userInfo[@"code"] intValue];
        int exitCode = (raw & 0x7f) == 0 ? ((raw >> 8) & 0xff) : (128 + (raw & 0x7f));
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 120 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
            [weakSelf handleExitWithCode:exitCode];
        });
    }];

    task_start(task);
    current = saved_current;

    [self startReader:_stdoutReadFd isStdErr:NO];
    [self startReader:_stderrReadFd isStdErr:YES];
    return YES;
}

- (BOOL)writeLine:(NSString *)line {
    NSString *payload = [line hasSuffix:@"\n"] ? line : [line stringByAppendingString:@"\n"];
    NSData *data = [payload dataUsingEncoding:NSUTF8StringEncoding];
    if (!data) return NO;
    return [self writeData:data];
}

- (BOOL)writeData:(NSData *)data {
    if (!self.isRunning || data.length == 0) return NO;
    NSData *copy = [data copy];
    dispatch_async(_writeQueue, ^{
        int fd = self->_stdinWriteFd;
        if (fd < 0) return;
        const uint8_t *bytes = copy.bytes;
        size_t remaining = copy.length;
        while (remaining > 0) {
            ssize_t w = write(fd, bytes, remaining);
            if (w < 0) {
                if (errno == EINTR) continue;
                break;
            }
            if (w == 0) break;
            bytes += w;
            remaining -= (size_t)w;
        }
    });
    return YES;
}

- (void)closeStdin {
    dispatch_async(_writeQueue, ^{
        if (self->_stdinWriteFd >= 0) {
            close(self->_stdinWriteFd);
            self->_stdinWriteFd = -1;
        }
    });
}

- (void)terminate {
    BOOL wasRunning = atomic_exchange_explicit(&_running, NO, memory_order_acq_rel);
    atomic_store_explicit(&_stopped, YES, memory_order_release);

    if (_exitObserver) {
        [[NSNotificationCenter defaultCenter] removeObserver:_exitObserver];
        _exitObserver = nil;
    }

    int pidToKill = _pid;
    _pid = -1;

    [self closeStdin];
    if (wasRunning && pidToKill > 1) {
        [ISHShellExecutor killProcessGroup:pidToKill];
    }
    [self closeReadPipesIfIdle];
}

- (void)handleExitWithCode:(int)exitCode {
    if (!atomic_exchange_explicit(&_running, NO, memory_order_acq_rel)) return;
    atomic_store_explicit(&_stopped, YES, memory_order_release);

    if (_exitObserver) {
        [[NSNotificationCenter defaultCenter] removeObserver:_exitObserver];
        _exitObserver = nil;
    }
    [self closeStdin];
    [self closeReadPipesIfIdle];

    ISHInteractiveExitCallback cb = _exitCallback;
    _exitCallback = nil;
    if (cb) {
        dispatch_async(dispatch_get_main_queue(), ^{ cb(exitCode); });
    }
}

- (void)closeReadPipesIfIdle {
    if (atomic_load_explicit(&_liveReaders, memory_order_acquire) > 0) return;
    @synchronized(self) {
        if (_stdoutReadFd >= 0) { close(_stdoutReadFd); _stdoutReadFd = -1; }
        if (_stderrReadFd >= 0) { close(_stderrReadFd); _stderrReadFd = -1; }
    }
}

- (void)startReader:(int)fd isStdErr:(BOOL)isStdErr {
    atomic_fetch_add_explicit(&_liveReaders, 1, memory_order_relaxed);
    dispatch_async(_readerQueue, ^{
        @try {
            char buf[8192];
            NSMutableData *pending = [NSMutableData data];
            NSMutableString *lineBuf = [NSMutableString string];
            struct pollfd pfd = { .fd = fd, .events = POLLIN };

            while (!atomic_load_explicit(&self->_stopped, memory_order_acquire)) {
                int pr = poll(&pfd, 1, 250);
                if (pr < 0) { if (errno == EINTR) continue; break; }
                if (pr == 0) continue;
                if ((pfd.revents & (POLLHUP | POLLERR)) && !(pfd.revents & POLLIN)) break;

                ssize_t n = read(fd, buf, sizeof(buf));
                if (n > 0) {
                    [pending appendBytes:buf length:(NSUInteger)n];
                    NSString *decoded = [[NSString alloc] initWithData:pending encoding:NSUTF8StringEncoding];
                    if (decoded) {
                        [pending setLength:0];
                        [lineBuf appendString:decoded];
                        [self flushLines:lineBuf isStdErr:isStdErr];
                    } else if (pending.length > 65536) {
                        NSString *fallback = [[NSString alloc] initWithData:pending encoding:NSISOLatin1StringEncoding] ?: @"";
                        [pending setLength:0];
                        [lineBuf appendString:fallback];
                        [self flushLines:lineBuf isStdErr:isStdErr];
                    }
                } else if (n == 0) {
                    break;
                } else if (errno != EAGAIN && errno != EWOULDBLOCK) {
                    break;
                }
            }
            if (pending.length > 0) {
                NSString *tail = [[NSString alloc] initWithData:pending encoding:NSUTF8StringEncoding]
                    ?: [[NSString alloc] initWithData:pending encoding:NSISOLatin1StringEncoding] ?: @"";
                [lineBuf appendString:tail];
            }
            if (lineBuf.length > 0 && self->_lineCallback) {
                NSString *rem = [lineBuf copy];
                ISHInteractiveLineCallback cb = self->_lineCallback;
                dispatch_async(dispatch_get_main_queue(), ^{ cb(rem, isStdErr); });
            }
        } @finally {
            int32_t left = atomic_fetch_sub_explicit(&self->_liveReaders, 1, memory_order_acq_rel) - 1;
            if (left <= 0 && atomic_load_explicit(&self->_stopped, memory_order_acquire)) {
                [self closeReadPipesIfIdle];
            }
        }
    });
}

- (void)flushLines:(NSMutableString *)lineBuf isStdErr:(BOOL)isStdErr {
    while (YES) {
        NSRange nl = [lineBuf rangeOfString:@"\n"];
        if (nl.location == NSNotFound) break;
        NSString *line = [lineBuf substringToIndex:nl.location];
        [lineBuf deleteCharactersInRange:NSMakeRange(0, nl.location + 1)];
        if (_lineCallback) {
            ISHInteractiveLineCallback cb = _lineCallback;
            dispatch_async(dispatch_get_main_queue(), ^{ cb(line, isStdErr); });
        }
    }
}

@end

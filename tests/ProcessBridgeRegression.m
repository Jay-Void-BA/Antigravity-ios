// SPDX-License-Identifier: GPL-3.0-only
#import <Foundation/Foundation.h>
#import "ISHInteractiveProcess.h"
#import "ISHKernel.h"
#import "ISHProcessArguments.h"
#import "ISHShellExecutor.h"

#include "ish/fs/fake.h"
#include "ish/kernel/calls.h"
#include "ish/kernel/init.h"

NSNotificationName const ISHProcessExitedNotification = @"ISHProcessExited";

// Boot the native guest in main. The launchers only need these kernel properties.
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wincomplete-implementation"
#pragma clang diagnostic ignored "-Wobjc-property-implementation"
@implementation ISHKernel
+ (instancetype)shared {
    static ISHKernel *instance;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ instance = [[ISHKernel alloc] init]; });
    return instance;
}
- (BOOL)isBooted { return YES; }
- (NSDictionary<NSString *, NSString *> *)customEnvironment { return nil; }
@end
#pragma clang diagnostic pop

static void check(BOOL passed, NSString *description) {
    if (passed) return;
    NSLog(@"FAIL: %@", description);
    exit(EXIT_FAILURE);
}

static void postExit(struct task *task, int code) {
    int pid = task->pid;
    dispatch_async(dispatch_get_main_queue(), ^{
        [[NSNotificationCenter defaultCenter] postNotificationName:ISHProcessExitedNotification
                                                            object:nil
                                                          userInfo:@{@"pid": @(pid), @"code": @(code)}];
    });
}

static void testPackedArguments(void) {
    const char expected[] = "tool\0\0你好\0";
    check([ISHPackProcessArguments(@[@"tool", @"", @"你好"])
           isEqualToData:[NSData dataWithBytes:expected length:sizeof(expected)]],
          @"UTF-8 and empty arguments must round-trip");
    NSString *largest = [@"" stringByPaddingToLength:ARGV_MAX - 2 withString:@"a" startingAtIndex:0];
    check(ISHPackProcessArguments(@[largest]).length == ARGV_MAX, @"Exact guest argument limit failed");
    check(!ISHPackProcessArguments(@[[largest stringByAppendingString:@"b"]]), @"Oversized argument accepted");
    unichar embeddedNUL[] = {'a', 0, 'b'};
    check(!ISHPackProcessArguments(@[[NSString stringWithCharacters:embeddedNUL length:3]]),
          @"Embedded NUL must not truncate an argument");
}

static void testFastExit(void) {
    NSMutableArray<NSNumber *> *times = [NSMutableArray array];
    for (NSUInteger attempt = 0; attempt < 12; attempt++) {
        NSTimeInterval start = NSProcessInfo.processInfo.systemUptime;
        ISHShellExecutionResult *result = [ISHShellExecutor executeCommandSync:@"exit 17"
                                                                      timeout:4
                                                                 lineCallback:nil];
        check(result.error == ISHShellExecutorErrorNone && result.exitCode == 17,
              @"Fast exit was lost");
        [times addObject:@((NSProcessInfo.processInfo.systemUptime - start) * 1000)];
    }
    [times sortUsingSelector:@selector(compare:)];
    printf("Fast shell commands: median %.1f ms across %lu exits\n",
           times[times.count / 2].doubleValue, (unsigned long)times.count);
}

static void testShellOutput(NSString *script, NSString *payload) {
    NSMutableArray<NSString *> *stdoutLines = [NSMutableArray array];
    NSMutableArray<NSString *> *stderrLines = [NSMutableArray array];
    ISHShellExecutionResult *result = [ISHShellExecutor executeCommandSync:script timeout:10
        lineCallback:^(NSString *line, BOOL isStdErr) {
            [isStdErr ? stderrLines : stdoutLines addObject:line];
        }];
    check(result.error == ISHShellExecutorErrorNone && result.exitCode == 23, @"Long shell command failed");
    check([result.output isEqualToString:[payload stringByAppendingString:@"\n\n尾"]], @"Shell stdout incomplete");
    check([result.errorOutput isEqualToString:@"警告\n末尾"], @"Shell stderr incomplete");
    check([stdoutLines isEqualToArray:@[payload, @"", @"尾"]] &&
          [stderrLines isEqualToArray:@[@"警告", @"末尾"]], @"Line callbacks must finish before completion");

    result = [ISHShellExecutor executeCommandSync:@"sleep 20 & printf tail; exit 7" timeout:4 lineCallback:nil];
    check(result.error == ISHShellExecutorErrorNone && result.exitCode == 7 &&
          [result.output isEqualToString:@"tail"], @"A descendant holding stdout open delayed or lost its parent's result");

    result = [ISHShellExecutor executeCommandSync:@"sleep 20" timeout:0.1 lineCallback:nil];
    check(result.error == ISHShellExecutorErrorTimeout, @"A silent guest command must still time out");
}

static void testInteractiveOutput(NSString *script, NSString *payload) {
    dispatch_semaphore_t done = dispatch_semaphore_create(0);
    __block ISHInteractiveProcess *process;
    dispatch_async(dispatch_get_main_queue(), ^{
        NSMutableArray<NSString *> *stdoutLines = [NSMutableArray array];
        NSMutableArray<NSString *> *stderrLines = [NSMutableArray array];
        process = [[ISHInteractiveProcess alloc] init];
        check([process startWithExecutable:@"/bin/sh" arguments:@[@"-c", script]
                           workingDirectory:@"/tmp" environment:nil
            lineCallback:^(NSString *line, BOOL isStdErr) {
                [isStdErr ? stderrLines : stdoutLines addObject:line];
            } exitCallback:^(int code) {
                check(code == 23, @"Interactive exit status was lost");
                check([stdoutLines isEqualToArray:@[payload, @"", @"尾"]] &&
                      [stderrLines isEqualToArray:@[@"警告", @"末尾"]], @"Interactive output was lost or arrived after exit");
                process = nil;
                dispatch_semaphore_signal(done);
            }], @"Interactive launch failed for long arguments");
    });
    check(dispatch_semaphore_wait(done, dispatch_time(DISPATCH_TIME_NOW, 10 * NSEC_PER_SEC)) == 0,
          @"Interactive completion timed out");
}

static char mainQueueKey;

static void testPreparedOutput(void) {
    dispatch_semaphore_t done = dispatch_semaphore_create(0);
    __block ISHInteractiveProcess *process;
    dispatch_async(dispatch_get_main_queue(), ^{
        NSString *script = @"import sys\n"
                            "for i in range(1024): print(f'{i:04d} ' + 'a' * 1024)\n"
                            "sys.stdout.flush()\n"
                            "sys.stdout.buffer.write(bytes([233]))\n"
                            "print('footer', file=sys.stderr)\n";
        const NSUInteger recordCount = 1024;
        __block NSUInteger nextRecord = 0;
        __block BOOL receivedFooter = NO;
        process = [[ISHInteractiveProcess alloc] init];
        check([process startWithExecutable:@"/usr/bin/python3" arguments:@[@"-c", script]
                           workingDirectory:nil environment:nil
            prepareOutput:^dispatch_block_t(NSArray<NSData *> *lines, BOOL isStdErr) {
                check(dispatch_get_specific(&mainQueueKey) == NULL, @"Output was prepared on the main queue");
                return ^{
                    check(dispatch_get_specific(&mainQueueKey) != NULL, @"Output was delivered off the main queue");
                    for (NSData *line in lines) {
                        if (isStdErr) {
                            check([line isEqualToData:[@"footer" dataUsingEncoding:NSUTF8StringEncoding]],
                                  @"Diagnostic line changed");
                            receivedFooter = YES;
                        } else if (nextRecord < recordCount) {
                            NSData *prefix = [[NSString stringWithFormat:@"%04lu ", (unsigned long)nextRecord]
                                dataUsingEncoding:NSUTF8StringEncoding];
                            check(line.length == 1029 &&
                                  [[line subdataWithRange:NSMakeRange(0, prefix.length)] isEqualToData:prefix],
                                  @"Raw output lost bytes or arrived out of order");
                            nextRecord++;
                        } else {
                            const uint8_t tail = 233;
                            check(nextRecord == recordCount &&
                                  [line isEqualToData:[NSData dataWithBytes:&tail length:1]],
                                  @"Unterminated non-UTF-8 output lost its raw bytes");
                            nextRecord++;
                        }
                    }
                };
            } exitCallback:^(int code) {
                check(code == 0 && receivedFooter && nextRecord == recordCount + 1,
                      @"Process exited before the queued output was delivered");
                process = nil;
                dispatch_semaphore_signal(done);
            }], @"Raw output process did not start");
    });
    check(dispatch_semaphore_wait(done, dispatch_time(DISPATCH_TIME_NOW, 10 * NSEC_PER_SEC)) == 0,
          @"Raw output completion timed out");
    puts("Guest output prepared off the main queue and delivered before process exit");
}

int main(int argc, char *argv[]) {
    @autoreleasepool {
        check(argc == 2, @"Provide the Alpine fakefs root directory");
        testPackedArguments();
        NSString *root = [NSString stringWithUTF8String:argv[1]];
        NSString *data = [root stringByAppendingPathComponent:@"data"];
        check(mount_root(&fakefs, data.fileSystemRepresentation) == 0, @"Mount fakefs");
        check(become_first_process() == 0, @"Start guest PID 1");
        current->thread = pthread_self();
        exit_hook = postExit;
        dispatch_queue_set_specific(dispatch_get_main_queue(), &mainQueueKey, &mainQueueKey, NULL);

        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            testFastExit();
            NSString *payload = [[@"" stringByPaddingToLength:64 * 1024 withString:@"a" startingAtIndex:0]
                                 stringByAppendingString:@"你好🚀"];
            NSString *script = [NSString stringWithFormat:
                @"printf '%%s\\n\\n\\345' '%@'; sleep 0.04; printf '\\260\\276'; "
                @"printf '警告\\n末尾' >&2; exit 23", payload];
            testShellOutput(script, payload);
            testInteractiveOutput(script, payload);
            testPreparedOutput();
            puts("iSH process bridge passed long arguments, split UTF-8, ordered output, and open descendant pipes");
            exit(EXIT_SUCCESS);
        });
    }
    dispatch_main();
}

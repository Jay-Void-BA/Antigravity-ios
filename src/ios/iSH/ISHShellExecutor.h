//
//  ISHShellExecutor.h
//  Antigravity for iOS — One-shot & streaming command runner in iSH-ARM64 (GPL-3.0)
//

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, ISHShellExecutorError) {
    ISHShellExecutorErrorNone = 0,
    ISHShellExecutorErrorProcessCreationFailed = -1,
    ISHShellExecutorErrorExecFailed = -2,
    ISHShellExecutorErrorTimeout = -3,
    ISHShellExecutorErrorCancelled = -4,
};

@interface ISHShellExecutionResult : NSObject
@property (nonatomic, readonly) int exitCode;
@property (nonatomic, readonly) int pid;
@property (nonatomic, readonly) ISHShellExecutorError error;
@property (nonatomic, readonly, copy) NSString *output;
@property (nonatomic, readonly, copy) NSString *errorOutput;
@property (nonatomic, readonly) NSTimeInterval duration;
@end

typedef void (^ISHShellLineCallback)(NSString *line, BOOL isStdErr);
typedef void (^ISHShellCompletionCallback)(ISHShellExecutionResult *result);

@interface ISHShellExecutor : NSObject

+ (int)executeCommand:(NSString *)command
         lineCallback:(nullable ISHShellLineCallback)lineCallback
           completion:(nullable ISHShellCompletionCallback)completion;

+ (int)executeCommand:(NSString *)command
          environment:(nullable NSDictionary<NSString *, NSString *> *)environment
         lineCallback:(nullable ISHShellLineCallback)lineCallback
           completion:(nullable ISHShellCompletionCallback)completion;

+ (int)executeExecutable:(NSString *)executable
               arguments:(nullable NSArray<NSString *> *)arguments
             environment:(nullable NSDictionary<NSString *, NSString *> *)environment
               stdinData:(nullable NSData *)stdinData
            lineCallback:(nullable ISHShellLineCallback)lineCallback
              completion:(nullable ISHShellCompletionCallback)completion;

+ (ISHShellExecutionResult *)executeCommandSync:(NSString *)command
                                        timeout:(NSTimeInterval)timeout
                                   lineCallback:(nullable ISHShellLineCallback)lineCallback;

+ (BOOL)killProcess:(int)pid withSignal:(int)signal;
+ (void)killProcessGroup:(int)pid;
+ (void)finalizeTimedOutPid:(int)pid;
+ (NSString *)leakGuardStatus;

@end

NS_ASSUME_NONNULL_END

//
//  ISHInteractiveProcess.h
//  Antigravity for iOS — Bidirectional long-lived process runner in iSH-ARM64
//  Used to host `agy acp` (JSON-RPC 2.0 over stdio) and `agy --input-format stream-json`.
//

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

typedef void (^ISHInteractiveLineCallback)(NSString *line, BOOL isStdErr);
typedef void (^ISHInteractiveExitCallback)(int exitCode);
typedef dispatch_block_t _Nullable (^ISHInteractiveOutputPreparation)(NSArray<NSData *> *lines, BOOL isStdErr);

@interface ISHInteractiveProcess : NSObject

@property (nonatomic, readonly) int pid;
@property (nonatomic, readonly) BOOL isRunning;

/// Start a long-lived guest process with open bidirectional stdin/stdout/stderr pipes.
/// Callbacks run on the main queue in stream order, with exit delivered after buffered output.
- (BOOL)startWithExecutable:(NSString *)executable
                  arguments:(nullable NSArray<NSString *> *)arguments
           workingDirectory:(nullable NSString *)workingDirectory
                environment:(nullable NSDictionary<NSString *, NSString *> *)environment
               lineCallback:(nullable ISHInteractiveLineCallback)lineCallback
               exitCallback:(nullable ISHInteractiveExitCallback)exitCallback;

/// Prepare batches of complete lines off the main queue. Stdout and stderr can
/// prepare concurrently, in order within each stream. The returned blocks
/// run on the main queue before exitCallback, or are discarded on termination.
- (BOOL)startWithExecutable:(NSString *)executable
                  arguments:(nullable NSArray<NSString *> *)arguments
           workingDirectory:(nullable NSString *)workingDirectory
                environment:(nullable NSDictionary<NSString *, NSString *> *)environment
              prepareOutput:(nullable ISHInteractiveOutputPreparation)prepareOutput
               exitCallback:(nullable ISHInteractiveExitCallback)exitCallback
    NS_SWIFT_NAME(start(withExecutable:arguments:workingDirectory:environment:prepareOutput:exitCallback:));

/// Write raw UTF-8 line (automatically appends '\n' if missing). Thread-safe.
- (BOOL)writeLine:(NSString *)line;

/// Write raw bytes to guest stdin. Thread-safe.
- (BOOL)writeData:(NSData *)data NS_SWIFT_NAME(write(_:));

/// Close guest stdin pipe (sends EOF to process).
- (void)closeStdin;

/// Gracefully terminate (SIGTERM -> SIGKILL process group) and stop reader threads.
- (void)terminate;

@end

NS_ASSUME_NONNULL_END

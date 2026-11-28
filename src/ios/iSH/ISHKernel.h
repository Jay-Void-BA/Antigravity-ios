//
//  ISHKernel.h
//  Antigravity for iOS — iSH-ARM64 kernel bridge (GPL-3.0)
//

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

extern NSNotificationName const ISHProcessExitedNotification;
extern NSNotificationName const ISHTerminalOutputNotification;

typedef void (^ISHOutputCallback)(NSData *data);
typedef NSString * _Nullable (^ISHCustomResolvConfProvider)(void);

@interface ISHKernel : NSObject

@property (class, readonly) ISHKernel *shared;
@property (nonatomic, readonly) BOOL isBooted;
@property (nonatomic, copy, nullable) ISHOutputCallback outputCallback;
@property (nonatomic, copy, nullable) NSDictionary<NSString *, NSString *> *customEnvironment;
@property (nonatomic, copy, nullable) ISHCustomResolvConfProvider customResolvConfProvider;

/// Boot iSH-ARM64 kernel with a fakefs root directory containing data/ and meta.db.
- (int)bootWithRootPath:(NSString *)rootPath;

/// AOJIT runtime switch (uses libish_aot.a AOT images when available).
+ (BOOL)isAOJITEnabled;
+ (void)setAOJITEnabled:(BOOL)enabled;
+ (NSString *)aojitStatusReport;

/// Launch an interactive PTY command (e.g. @[@"/bin/sh", @"-l"]).
- (int)executeCommand:(NSArray<NSString *> *)command;
- (void)sendInput:(NSData *)data;
- (void)sendInputString:(NSString *)input;
- (void)setTerminalSize:(int)columns rows:(int)rows;

/// Bind-mount host directory into fakefs.
- (int)bindMountPath:(NSString *)linuxPath toHostPath:(NSString *)hostPath;
- (int)bindMountPath:(NSString *)linuxPath toHostPath:(NSString *)hostPath readOnly:(BOOL)readOnly;
- (int)bindUnmountPath:(NSString *)linuxPath;

/// Re-read system or custom DNS settings and update /etc/resolv.conf.
- (void)refreshDns;
@property (nonatomic, readonly, nullable) NSString *dnsHostPath;

/// Closed-loop Background CPU Governor (keeps background guest CPU within iOS limits).
- (void)beginBackgroundCPUGovernor;
- (void)endBackgroundCPUGovernor;
- (NSDictionary<NSString *, id> *)backgroundCPUGovernorStatus;

/// Guest resource telemetry.
- (void)getGuestProcessCount:(int * _Nullable)processCount anonBytes:(int64_t * _Nullable)anonBytes;

@end

NS_ASSUME_NONNULL_END

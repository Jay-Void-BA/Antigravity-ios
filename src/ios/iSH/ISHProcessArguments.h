// SPDX-License-Identifier: GPL-3.0-only
#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

// Pack UTF-8 arguments for do_execve, with a NUL after each string and the list.
// Returns nil if an argument can't be represented or the guest limit is exceeded.
NSData * _Nullable ISHPackProcessArguments(NSArray<NSString *> *arguments);

NS_ASSUME_NONNULL_END

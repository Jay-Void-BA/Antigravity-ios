// SPDX-License-Identifier: GPL-3.0-only
#import "ISHProcessArguments.h"

#include <string.h>
#include "ish/kernel/calls.h"

NSData *ISHPackProcessArguments(NSArray<NSString *> *arguments) {
    const char terminator = '\0';
    NSMutableData *packed = [NSMutableData data];
    for (NSString *argument in arguments) {
        // Keep a byte for the final NUL. UTF-8 requires at least as many
        // bytes as the string has UTF-16 code units.
        NSUInteger remaining = ARGV_MAX - packed.length - 1;
        if (argument.length >= remaining) return nil;
        NSData *bytes = [argument dataUsingEncoding:NSUTF8StringEncoding];
        if (!bytes || bytes.length >= remaining ||
            (bytes.length > 0 && memchr(bytes.bytes, '\0', bytes.length))) return nil;
        [packed appendData:bytes];
        [packed appendBytes:&terminator length:1];
    }
    [packed appendBytes:&terminator length:1];
    return packed;
}

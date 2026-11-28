//
//  CurrentRoot.m
//  Antigravity for iOS — adapted from OpenMinis / iSH-ARM64 (GPL-3.0)
//

#import "CurrentRoot.h"
#include "ish/kernel/calls.h"
#include "ish/fs/path.h"

static ssize_t agy_read_file(const char *path, char *buf, size_t size) {
    struct fd *fd = generic_open(path, O_RDONLY_, 0);
    if (IS_ERR(fd)) return PTR_ERR(fd);
    ssize_t n = fd->ops->read(fd, buf, size);
    fd_close(fd);
    if (n == (ssize_t)size) return _ENAMETOOLONG;
    return n;
}

static ssize_t agy_write_file(const char *path, const char *buf, size_t size) {
    struct fd *fd = generic_open(path, O_WRONLY_ | O_CREAT_ | O_TRUNC_, 0644);
    if (IS_ERR(fd)) return PTR_ERR(fd);
    ssize_t n = fd->ops->write(fd, buf, size);
    fd_close(fd);
    return n;
}

void FsApplyOverlay(void) {
    NSURL *bundleURL = [NSBundle.mainBundle URLForResource:@"RootfsPatch" withExtension:@"bundle"];
    if (bundleURL == nil) {
        NSLog(@"[RootfsPatch] bundle not found, skipping overlay");
        return;
    }
    NSBundle *patchBundle = [NSBundle bundleWithURL:bundleURL];
    NSURL *manifestURL = [patchBundle URLForResource:@"manifest" withExtension:@"plist"];
    if (manifestURL == nil) return;

    NSDictionary *manifest = [NSDictionary dictionaryWithContentsOfURL:manifestURL];
    int patchVersion = [manifest[@"version"] intValue];
    if (patchVersion <= 0) return;

    char buf[100];
    int installedVersion = 0;
    ssize_t n = agy_read_file("/ish/overlay-version", buf, sizeof(buf));
    if (n > 0) {
        buf[n] = '\0';
        installedVersion = atoi(buf);
    }
    if (installedVersion >= patchVersion) {
        NSLog(@"[RootfsPatch] v%d already installed, skipping", installedVersion);
        return;
    }

    NSArray *files = manifest[@"files"];
    if (!files) return;

    int applied = 0;
    for (NSDictionary *entry in files) {
        NSString *src = entry[@"src"];
        NSString *dst = entry[@"dst"];
        if (!src || !dst) continue;

        NSString *parentDir = [dst stringByDeletingLastPathComponent];
        if (parentDir.length > 1) {
            generic_mkdirat(AT_PWD, parentDir.UTF8String, 0755);
        }
        NSURL *srcURL = [patchBundle.bundleURL URLByAppendingPathComponent:src];
        NSData *data = [NSData dataWithContentsOfURL:srcURL];
        if (!data) continue;

        if (agy_write_file(dst.UTF8String, data.bytes, data.length) >= 0) {
            applied++;
        }
    }

    generic_mkdirat(AT_PWD, "/ish", 0755);
    NSString *versionStr = [NSString stringWithFormat:@"%d\n", patchVersion];
    agy_write_file("/ish/overlay-version", versionStr.UTF8String,
                   [versionStr lengthOfBytesUsingEncoding:NSUTF8StringEncoding]);
    NSLog(@"[RootfsPatch] applied %d file(s), now at v%d", applied, patchVersion);
}

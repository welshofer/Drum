#import "System.h"
#import <SystemConfiguration/SystemConfiguration.h>
#import <libproc.h>
#import <locale.h>
#import <sys/stat.h>
#import <unistd.h>
#import <xlocale.h>

NSString *DRMProcessName(pid_t pid) {
    char name[256] = "";
    int length = pid > 0 ? proc_name(pid, name, sizeof name) : 0;
    return length > 0 ? [[NSString alloc] initWithBytes:name length:(NSUInteger)length encoding:NSUTF8StringEncoding] ?: @"?" : @"";
}

pid_t DRMGroupInFront(int terminal) { return terminal >= 0 ? tcgetpgrp(terminal) : -1; }

static NSString *FileOf(uint32_t device, uint64_t inode) { return [NSString stringWithFormat:@"%u:%llu", device, inode]; }

BOOL DRMFolderOf(pid_t pid, NSString **path, NSString **file) {
    struct proc_vnodepathinfo info;
    if (pid <= 0 || proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &info, sizeof info) != (int)sizeof info) return NO;
    info.pvi_cdir.vip_path[sizeof info.pvi_cdir.vip_path - 1] = 0;
    *path = [NSFileManager.defaultManager stringWithFileSystemRepresentation:info.pvi_cdir.vip_path length:strlen(info.pvi_cdir.vip_path)];
    *file = FileOf(info.pvi_cdir.vip_vi.vi_stat.vst_dev, info.pvi_cdir.vip_vi.vi_stat.vst_ino);
    return (*path).length > 0;
}

BOOL DRMFolderIsUsable(NSString *path, NSString *file) {
    struct stat status;
    if (!path.length || access(path.fileSystemRepresentation, X_OK) != 0 || stat(path.fileSystemRepresentation, &status) != 0) return NO;
    return S_ISDIR(status.st_mode) && (!file.length || [file isEqual:FileOf((uint32_t)status.st_dev, status.st_ino)]);
}

BOOL DRMCanRun(NSString *program) {
    struct stat status;
    return program.length && access(program.fileSystemRepresentation, X_OK) == 0 && stat(program.fileSystemRepresentation, &status) == 0 && S_ISREG(status.st_mode);
}

NSString *DRMHostNames(void) {
    char kernel[256] = "";
    gethostname(kernel, sizeof kernel - 1);
    NSString *network = CFBridgingRelease(SCDynamicStoreCopyLocalHostName(NULL));
    return [NSString stringWithFormat:@"%@\n%@\n%@.local", @(kernel) ?: @"", network ?: @"", network ?: @""];
}

NSString *DRMLanguageSetting(NSString *language, NSString *region) {
    NSString *fallback = @"en_US.UTF-8";
    NSLocale *locale = [NSLocale localeWithLocaleIdentifier:language];
    NSString *code = locale.languageCode, *country = locale.regionCode ?: region;
    if (!code.length || !country.length) return fallback;
    // Serbian comes in two scripts, and the plain locale is the Cyrillic one.
    for (NSString *script in [locale.scriptCode isEqual:@"Latn"] ? @[@"@latin", @""] : @[@""]) {
        NSString *name = [NSString stringWithFormat:@"%@_%@.UTF-8%@", code, country, script];
        locale_t found = newlocale(LC_CTYPE_MASK, name.UTF8String, NULL);
        if (!found) continue;
        freelocale(found);
        return name;
    }
    return fallback;
}

#import <Foundation/Foundation.h>
#import <sys/types.h>

NS_ASSUME_NONNULL_BEGIN

/// What only the system can tell: which program has the terminal, where the shell is, and the
/// Mac's names and language.

/// A process's name, or "" once it has gone.
NSString *DRMProcessName(pid_t pid);
/// The process group in front, given Drum's end of the terminal.
pid_t DRMGroupInFront(int terminal);
/// Where a process is, and what tells that folder from another one with the same path.
BOOL DRMFolderOf(pid_t pid, NSString *_Nullable *_Nonnull path, NSString *_Nullable *_Nonnull file);
/// Whether a shell can start there and it is still the same folder. An empty `file` fits any.
BOOL DRMFolderIsUsable(NSString *path, NSString *file);
BOOL DRMCanRun(NSString *program);
/// The kernel's name for this Mac, which shells report, and the one on the network, on lines.
NSString *DRMHostNames(void);
/// The first language in System Settings as LANG, if the system has a locale for it.
NSString *DRMLanguageSetting(NSString *language, NSString *_Nullable region);

NS_ASSUME_NONNULL_END

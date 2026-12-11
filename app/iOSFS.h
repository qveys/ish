//
//  iOSFS.h
//  iSH
//
//  Created by Noah Peeters on 26.10.19.
//

#import <Foundation/Foundation.h>

extern const struct fs_ops iosfs;
extern const struct fs_ops iosfs_unsafe;

void iosfs_init(void);
void iosfs_clear_all_bookmarks(void); // for recovery

// The iOS folders that are mounted at boot, one entry per mount:
//   @"point"  NSString, the path the folder has inside iSH
//   @"url"    NSString, the iOS path, or an empty string when the bookmark can
//             no longer be resolved (the folder was deleted or moved)
//   @"unsafe" NSNumber, whether the mount has raw read-write access
// Only call from the main thread.
NSArray<NSDictionary<NSString *, id> *> *iosfs_mount_list(void);

// Mounts an iOS folder at a path inside iSH and remembers it across restarts.
// The URL has to come from a document picker. Returns 0 or a negative errno.
// Only call from the main thread.
int iosfs_add_mount(NSURL *url, NSString *point, BOOL unsafe);

// Remounts an existing mount with or without raw read-write access.
// Returns 0 or a negative errno.
int iosfs_set_mount_unsafe(NSString *point, BOOL unsafe);

// Unmounts a mount and forgets it. Returns 0, or _EBUSY when something is
// still using the mount (in which case it is kept).
int iosfs_remove_mount(NSString *point);

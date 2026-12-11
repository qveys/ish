//
//  ISHCommandCapture.h
//  iSH
//
//  A pseudo terminal driver that collects the output a guest writes to its
//  terminal instead of displaying it in a Terminal object. Used to run
//  commands without any UI, see ISHCommandRunner.
//

#import <Foundation/Foundation.h>

#if !ISH_LINUX

#include "fs/tty.h"

NS_ASSUME_NONNULL_BEGIN

@interface ISHCommandCapture : NSObject

// Total number of bytes the guest has written, including any dropped ones.
@property (readonly, nonatomic) unsigned long long totalBytes;
// Set once output has been dropped because of byteLimit.
@property (readonly, nonatomic, getter=isTruncated) BOOL truncated;
// Maximum number of bytes kept, defaults to 256 KiB.
@property (nonatomic) NSUInteger byteLimit;

// Everything captured so far, decoded as UTF-8 and falling back to Latin-1 for
// output that isn't valid UTF-8.
- (NSString *)outputString;

// Opens a fresh pseudo terminal whose output lands in a new capture object.
// On success the returned tty holds a reference to the capture, and a
// reference of its own must eventually be released with tty_release().
// On failure an ERR_PTR is returned and *outCapture is left untouched.
+ (struct tty *)openCapture:(ISHCommandCapture *__strong _Nullable *_Nullable)outCapture;

@end

NS_ASSUME_NONNULL_END

#endif

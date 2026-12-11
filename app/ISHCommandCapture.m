//
//  ISHCommandCapture.m
//  iSH
//

#import "ISHCommandCapture.h"

#if !ISH_LINUX

#include "kernel/errno.h"
#include "fs/devices.h"

static const NSUInteger ISHCommandCaptureDefaultByteLimit = 256 * 1024;

@interface ISHCommandCapture ()
- (void)appendBytes:(const void *)bytes length:(NSUInteger)length;
@end

@implementation ISHCommandCapture {
    NSMutableData *_buffer;
}

@synthesize byteLimit = _byteLimit;

- (instancetype)init {
    if (self = [super init]) {
        _buffer = [NSMutableData dataWithCapacity:1 << 14];
        _byteLimit = ISHCommandCaptureDefaultByteLimit;
    }
    return self;
}

// Called from the guest's thread by the tty write op. Never blocks: the guest
// gets told everything was written, even what we dropped.
- (void)appendBytes:(const void *)bytes length:(NSUInteger)length {
    @synchronized (self) {
        _totalBytes += length;
        NSUInteger room = _buffer.length < _byteLimit ? _byteLimit - _buffer.length : 0;
        NSUInteger copied = MIN(length, room);
        if (copied > 0)
            [_buffer appendBytes:bytes length:copied];
        if (copied < length)
            _truncated = YES;
    }
}

- (NSString *)outputString {
    NSData *data;
    @synchronized (self) {
        data = [_buffer copy];
    }
    // Guest output is usually UTF-8, but a program can always write garbage.
    NSString *string = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
    if (string == nil)
        string = [[NSString alloc] initWithData:data encoding:NSISOLatin1StringEncoding];
    return string ?: @"";
}

- (NSUInteger)byteLimit {
    @synchronized (self) {
        return _byteLimit;
    }
}

- (void)setByteLimit:(NSUInteger)byteLimit {
    @synchronized (self) {
        _byteLimit = MAX(byteLimit, 4096);
    }
}

static int ISHCommandCaptureTTYInit(struct tty *tty) {
    // This is called with ttys_lock held, and the main thread can take ttys_lock
    // too, so release it before touching the runtime. Same dance as ios_tty_init.
    unlock(&ttys_lock);
    ISHCommandCapture *capture = [[ISHCommandCapture alloc] init];
    tty->data = (void *) CFBridgingRetain(capture);
    lock(&ttys_lock);
    return 0;
}

static int ISHCommandCaptureTTYWrite(struct tty *tty, const void *buf, size_t len, bool blocking) {
    ISHCommandCapture *capture = (__bridge ISHCommandCapture *) tty->data;
    [capture appendBytes:buf length:len];
    return (int) len;
}

static void ISHCommandCaptureTTYCleanup(struct tty *tty) {
    void *data = tty->data;
    tty->data = NULL;
    // CFBridgingRelease hands the reference over to ARC, which releases it here.
    __unused ISHCommandCapture *capture = CFBridgingRelease(data);
}

static struct tty_driver_ops ISHCommandCaptureTTYOPS = {
    .init = ISHCommandCaptureTTYInit,
    .write = ISHCommandCaptureTTYWrite,
    .cleanup = ISHCommandCaptureTTYCleanup,
};

// pty_open_fake() overwrites ttys/limit/major, so this must not be declared
// with DEFINE_TTY_DRIVER.
static struct tty_driver ISHCommandCaptureDriver = {
    .ops = &ISHCommandCaptureTTYOPS,
};

+ (struct tty *)openCapture:(ISHCommandCapture *__strong _Nullable *_Nullable)outCapture {
    struct tty *tty = pty_open_fake(&ISHCommandCaptureDriver);
    if (IS_ERR(tty))
        return tty;
    if (outCapture != NULL)
        *outCapture = (__bridge ISHCommandCapture *) tty->data;
    return tty;
}

@end

#endif

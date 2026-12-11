//
//  ISHCommandRunner.h
//  iSH
//
//  Runs a shell script inside the already booted iSH kernel, with no terminal
//  and no UI, so that a Shortcuts action can execute commands without opening
//  the app. See app/Intents/RunISHCommandsIntent.swift.
//

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

extern NSString *const ISHCommandRunnerErrorDomain;

typedef NS_ENUM(NSInteger, ISHCommandRunnerErrorCode) {
    ISHCommandRunnerErrorUnsupportedBuild = 1,
    ISHCommandRunnerErrorNotBooted,
    ISHCommandRunnerErrorNoRoot,
    ISHCommandRunnerErrorAlreadyRunning,
    ISHCommandRunnerErrorEmptyScript,
    ISHCommandRunnerErrorInvalidScript,
    ISHCommandRunnerErrorScriptTooLong,
    ISHCommandRunnerErrorSessionStartFailed,
};

// output is the combined stdout and stderr of the script, with CRLF and ANSI
// escape sequences removed. exitStatus is the shell's exit status, or the
// signal number in the low byte when it was killed. timedOut is set when the
// script was stopped by the timeout, in which case output is partial and
// exitStatus is -1. error is non-nil only when the script never ran.
typedef void (^ISHCommandCompletion)(NSString *output, int exitStatus, BOOL timedOut, NSError *_Nullable error);

@interface ISHCommandRunner : NSObject

+ (instancetype)sharedRunner;

// NO in builds that don't run the iSH kernel (the iSH+Linux scheme).
+ (BOOL)isSupported;

// Only one script runs at a time; a second call fails with
// ISHCommandRunnerErrorAlreadyRunning. The completion is always called exactly
// once, on a private queue, never synchronously.
- (void)runScript:(NSString *)script
          timeout:(NSTimeInterval)timeout
       completion:(ISHCommandCompletion)completion;

@end

NS_ASSUME_NONNULL_END

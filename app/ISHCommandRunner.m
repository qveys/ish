//
//  ISHCommandRunner.m
//  iSH
//

#import "ISHCommandRunner.h"
#import "AppDelegate.h"
#import "Roots.h"

#if !ISH_LINUX
#import "ISHCommandCapture.h"
#include "kernel/calls.h"
#include "kernel/errno.h"
#include "kernel/fs.h"
#include "kernel/init.h"
#include "kernel/signal.h"
#include "kernel/task.h"
#include "fs/devices.h"
#include "fs/fd.h"
#include "fs/tty.h"
#include <pthread.h>
#include <string.h>
#endif

NSString *const ISHCommandRunnerErrorDomain = @"ISHCommandRunnerErrorDomain";

static const NSUInteger ISHCommandRunnerMaxScriptBytes = 64 * 1024;
#if !ISH_LINUX
static const NSTimeInterval ISHCommandRunnerMinTimeout = 5;
static const NSTimeInterval ISHCommandRunnerMaxTimeout = 25;
static const NSTimeInterval ISHCommandRunnerCleanupGrace = 30;
#endif

static NSError *ISHCommandError(ISHCommandRunnerErrorCode code, NSString *message) {
    return [NSError errorWithDomain:ISHCommandRunnerErrorDomain
                               code:code
                           userInfo:@{NSLocalizedDescriptionKey: message}];
}

static dispatch_queue_t ISHCommandRunQueue(void) {
    static dispatch_queue_t queue;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        queue = dispatch_queue_create("app.ish.commandrunner", DISPATCH_QUEUE_SERIAL);
    });
    return queue;
}

// The completion must never run on the thread that called runScript:, which can
// be the main thread when the app is launched for the intent.
static void ISHCommandDeliver(ISHCommandCompletion completion, NSString *output, int status, BOOL timedOut, NSError *error) {
    dispatch_async(ISHCommandRunQueue(), ^{
        completion(output, status, timedOut, error);
    });
}

#if !ISH_LINUX

@class ISHCommandRun;

@interface ISHCommandRunner ()
- (void)runDidFinish:(ISHCommandRun *)run;
@end

static NSString *ISHCommandStripANSI(NSString *string) {
    static NSRegularExpression *controlSequence, *operatingSystemCommand;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        controlSequence = [NSRegularExpression regularExpressionWithPattern:@"[\\x1B\\x9B]\\[[0-?]*[ -/]*[@-~]"
                                                                   options:0 error:NULL];
        operatingSystemCommand = [NSRegularExpression regularExpressionWithPattern:@"[\\x1B\\x9B]\\][0-?]*;"
                                                                          options:0 error:NULL];
    });
    NSMutableString *result = [string mutableCopy];
    [operatingSystemCommand replaceMatchesInString:result options:0 range:NSMakeRange(0, result.length) withTemplate:@" "];
    [controlSequence replaceMatchesInString:result options:0 range:NSMakeRange(0, result.length) withTemplate:@" "];
    return result;
}

// What the guest writes goes to a terminal, so convert CRLF back to LF and
// strip escape sequences: the result ends up in a Shortcuts text field.
static NSString *ISHCommandNormalizeOutput(NSString *raw, BOOL truncated) {
    NSString *output = [raw stringByReplacingOccurrencesOfString:@"\r\n" withString:@"\n"];
    output = ISHCommandStripANSI(output);
    if (truncated)
        output = [output stringByAppendingString:@"\n[sortie tronquée]"];
    return output;
}

static void *ISHCommandRunThread(void *context);

@interface ISHCommandRun : NSObject

@property (nonatomic, copy) NSString *script;
@property (nonatomic) NSTimeInterval timeout;
@property (nonatomic, copy) ISHCommandCompletion completion;
@property (nonatomic, weak) ISHCommandRunner *owner;

- (void)start;

@end

@implementation ISHCommandRun {
    int _pid;
    BOOL _completionDelivered;
    BOOL _cleanedUp;
    BOOL _removedFromOwner;
    ISHCommandCapture *_capture;
    struct tty *_tty;
    id _exitObserver;
}

- (void)start {
    // Register before starting the shell so that a script that exits
    // immediately can't be missed. ios_handle_exit posts on the main queue.
    __weak ISHCommandRun *weakSelf = self;
    _exitObserver = [NSNotificationCenter.defaultCenter addObserverForName:ProcessExitedNotification
                                                                   object:nil
                                                                    queue:nil
                                                               usingBlock:^(NSNotification *notif) {
        [weakSelf processExited:notif];
    }];

    // The session has to be built on a thread of its own: `current` is thread
    // local and the threads of a dispatch queue get recycled with a stale one.
    pthread_t thread;
    int err = pthread_create(&thread, NULL, ISHCommandRunThread, (void *) CFBridgingRetain(self));
    if (err != 0) {
        [self finishWithError:ISHCommandError(ISHCommandRunnerErrorSessionStartFailed,
                                              [NSString stringWithFormat:@"impossible de démarrer un fil d’exécution (erreur %d)", err])];
        return;
    }
    pthread_detach(thread);

    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t) (self.timeout * NSEC_PER_SEC)),
                   ISHCommandRunQueue(), ^{
        [weakSelf timeoutFired];
    });
}

- (void)startSession {
    // A NUL byte would silently truncate the script, since the kernel takes a
    // packed C string.
    NSData *scriptData = [self.script dataUsingEncoding:NSUTF8StringEncoding];
    if (scriptData == nil || memchr(scriptData.bytes, 0, scriptData.length) != NULL) {
        [self finishWithError:ISHCommandError(ISHCommandRunnerErrorInvalidScript,
                                              @"les commandes ne sont pas du texte valide")];
        return;
    }

    int err = become_new_init_child();
    if (err < 0) {
        [self finishWithError:ISHCommandError(ISHCommandRunnerErrorSessionStartFailed,
                                              [NSString stringWithFormat:@"impossible de créer une session (erreur %d)", err])];
        return;
    }

    ISHCommandCapture *capture = nil;
    struct tty *tty = [ISHCommandCapture openCapture:&capture];
    if (IS_ERR(tty)) {
        [self finishWithError:ISHCommandError(ISHCommandRunnerErrorSessionStartFailed,
                                              [NSString stringWithFormat:@"impossible d’ouvrir un terminal (erreur %ld)", (long) PTR_ERR(tty)])];
        return;
    }
    @synchronized (self) {
        _tty = tty;
        _capture = capture;
    }

    // The terminal exists to catch output, nothing else: no echo, but keep
    // canonical mode so that the EOT below still means end of file.
    lock(&tty->lock);
    tty->termios.lflags &= ~(ECHO_ | ECHOE_ | ECHOK_ | ECHOKE_ | ECHOCTL_);
    tty_set_winsize(tty, (struct winsize_) {.row = 24, .col = 80});
    unlock(&tty->lock);

    NSString *stdioPath = [NSString stringWithFormat:@"/dev/pts/%d", tty->num];
    err = create_stdio(stdioPath.fileSystemRepresentation, TTY_PSEUDO_SLAVE_MAJOR, tty->num);
    if (err < 0) {
        [self finishWithError:ISHCommandError(ISHCommandRunnerErrorSessionStartFailed,
                                              [NSString stringWithFormat:@"impossible d’attacher le terminal (erreur %d)", err])];
        return;
    }

    // Anything reading stdin gets end of file instead of blocking until the
    // timeout. Pushed before the shell runs so there is no race.
    tty_input(tty, "\x04", 1, false);

    // Start where the user would land in an interactive session.
    struct fd *pwd = generic_open("/root", O_RDONLY_, 0);
    if (!IS_ERR(pwd))
        fs_chdir(current->fs, pwd);

    NSMutableData *argv = [NSMutableData data];
    for (NSString *argument in @[@"/bin/sh", @"-l", @"-c", self.script]) {
        [argv appendData:[argument dataUsingEncoding:NSUTF8StringEncoding]];
        [argv appendBytes:"\0" length:1];
    }

    NSArray<NSString *> *environment = @[
        @"TERM=xterm-256color",
        @"HOME=/root",
        @"USER=root",
        @"LOGNAME=root",
        @"SHELL=/bin/sh",
        @"PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin",
    ];
    NSMutableData *envp = [NSMutableData data];
    for (NSString *entry in environment) {
        [envp appendData:[entry dataUsingEncoding:NSUTF8StringEncoding]];
        [envp appendBytes:"\0" length:1];
    }

    err = do_execve("/bin/sh", 4, argv.bytes, envp.bytes);
    if (err < 0) {
        [self finishWithError:ISHCommandError(ISHCommandRunnerErrorSessionStartFailed,
                                              [NSString stringWithFormat:@"impossible d’exécuter /bin/sh (erreur %d)", err])];
        return;
    }

    @synchronized (self) {
        _pid = current->pid;
    }
    task_start(current);
    current = NULL;
}

- (void)processExited:(NSNotification *)notif {
    int pid = [notif.userInfo[@"pid"] intValue];
    int sessionPid;
    @synchronized (self) {
        sessionPid = _pid;
    }
    if (sessionPid == 0 || pid != sessionPid)
        return;

    int code = [notif.userInfo[@"code"] intValue];
    // The status is the high byte and the signal the low one, as in the wait()
    // status that xX_main_Xx.h decodes. The notification is posted on the main
    // queue, so collect the output somewhere else.
    dispatch_async(ISHCommandRunQueue(), ^{
        [self deliverWithOutput:[self capturedOutput] status:code >> 8 timedOut:NO error:nil];
        [self removeFromOwner];
        [self cleanup];
    });
}

- (void)timeoutFired {
    @synchronized (self) {
        if (_completionDelivered || _cleanedUp)
            return;
    }
    NSString *output = [self capturedOutput];
    [self killSession];
    [self deliverWithOutput:output status:-1 timedOut:YES error:nil];
    [self removeFromOwner];
    // The guest may still be running: keep the observer to clean up when it
    // finally goes away, and force it after a grace period.
    ISHCommandRun *strongSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t) (ISHCommandRunnerCleanupGrace * NSEC_PER_SEC)),
                   ISHCommandRunQueue(), ^{
        [strongSelf cleanup];
    });
}

- (void)killSession {
    int pid;
    @synchronized (self) {
        pid = _pid;
    }
    if (pid == 0)
        return;
    // Best effort: the kill can race with the process exiting on its own.
    lock(&pids_lock);
    struct task *task = pid_get_task(pid);
    if (task != NULL)
        send_signal(task, SIGKILL_, SIGINFO_NIL);
    unlock(&pids_lock);
}

- (NSString *)capturedOutput {
    ISHCommandCapture *capture;
    @synchronized (self) {
        capture = _capture;
    }
    if (capture == nil)
        return @"";
    NSString *output = ISHCommandNormalizeOutput([capture outputString], capture.isTruncated);
    return output;
}

- (void)finishWithError:(NSError *)error {
    [self deliverWithOutput:@"" status:-1 timedOut:NO error:error];
    [self removeFromOwner];
    [self cleanup];
}

- (void)deliverWithOutput:(NSString *)output status:(int)status timedOut:(BOOL)timedOut error:(NSError *)error {
    ISHCommandCompletion completion;
    @synchronized (self) {
        if (_completionDelivered)
            return;
        _completionDelivered = YES;
        completion = self.completion;
        self.completion = nil;
    }
    if (completion == nil)
        return;
    ISHCommandDeliver(completion, output, status, timedOut, error);
}

- (void)removeFromOwner {
    @synchronized (self) {
        if (_removedFromOwner)
            return;
        _removedFromOwner = YES;
    }
    [self.owner runDidFinish:self];
}

- (void)cleanup {
    struct tty *tty;
    id observer;
    @synchronized (self) {
        if (_cleanedUp)
            return;
        _cleanedUp = YES;
        tty = _tty;
        _tty = NULL;
        _capture = nil;
        observer = _exitObserver;
        _exitObserver = nil;
    }
    if (observer != nil)
        [NSNotificationCenter.defaultCenter removeObserver:observer];
    if (tty != NULL) {
        lock(&ttys_lock);
        tty_release(tty);
        unlock(&ttys_lock);
    }
}

@end

static void *ISHCommandRunThread(void *context) {
    ISHCommandRun *run = (__bridge_transfer ISHCommandRun *) context;
    @autoreleasepool {
        [run startSession];
    }
    return NULL;
}

#endif

@implementation ISHCommandRunner {
#if !ISH_LINUX
    NSMutableArray<ISHCommandRun *> *_runningRuns;
#endif
}

+ (instancetype)sharedRunner {
    static ISHCommandRunner *runner;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        runner = [[ISHCommandRunner alloc] init];
    });
    return runner;
}

+ (BOOL)isSupported {
#if ISH_LINUX
    return NO;
#else
    return YES;
#endif
}

- (void)runScript:(NSString *)script timeout:(NSTimeInterval)timeout completion:(ISHCommandCompletion)completion {
    if (script.length == 0) {
        ISHCommandDeliver(completion, @"", -1, NO,
                          ISHCommandError(ISHCommandRunnerErrorEmptyScript, @"il n’y a aucune commande à exécuter"));
        return;
    }
    if ([script lengthOfBytesUsingEncoding:NSUTF8StringEncoding] > ISHCommandRunnerMaxScriptBytes) {
        ISHCommandDeliver(completion, @"", -1, NO,
                          ISHCommandError(ISHCommandRunnerErrorScriptTooLong,
                                          [NSString stringWithFormat:@"les commandes dépassent %lu Kio",
                                           (unsigned long) (ISHCommandRunnerMaxScriptBytes / 1024)]));
        return;
    }

#if ISH_LINUX
    ISHCommandDeliver(completion, @"", -1, NO,
                      ISHCommandError(ISHCommandRunnerErrorUnsupportedBuild,
                                      @"ce build d’iSH (iSH+Linux) ne prend pas encore en charge l’exécution en arrière-plan"));
#else
    if ([AppDelegate bootError] != 0) {
        ISHCommandDeliver(completion, @"", -1, NO,
                          ISHCommandError(ISHCommandRunnerErrorNotBooted,
                                          [NSString stringWithFormat:@"iSH n’a pas pu démarrer (erreur %d), ouvre l’application pour voir ce qui se passe",
                                           [AppDelegate bootError]]));
        return;
    }
    lock(&pids_lock);
    BOOL booted = pid_get_task(1) != NULL;
    unlock(&pids_lock);
    if (!booted) {
        ISHCommandDeliver(completion, @"", -1, NO,
                          ISHCommandError(ISHCommandRunnerErrorNotBooted,
                                          @"le noyau d’iSH n’est pas démarré, ouvre l’application une première fois"));
        return;
    }

    NSString *rootName = [Roots instance].defaultRoot;
    if (rootName.length == 0) {
        ISHCommandDeliver(completion, @"", -1, NO,
                          ISHCommandError(ISHCommandRunnerErrorNoRoot,
                                          @"aucun système de fichiers n’est installé, ouvre iSH une première fois"));
        return;
    }

    ISHCommandRun *run = [[ISHCommandRun alloc] init];
    run.script = script;
    run.timeout = MIN(MAX(timeout, ISHCommandRunnerMinTimeout), ISHCommandRunnerMaxTimeout);
    run.completion = completion;
    run.owner = self;

    @synchronized (self) {
        if (_runningRuns.count > 0) {
            ISHCommandDeliver(completion, @"", -1, NO,
                              ISHCommandError(ISHCommandRunnerErrorAlreadyRunning,
                                              @"une autre suite de commandes est déjà en cours d’exécution"));
            return;
        }
        if (_runningRuns == nil)
            _runningRuns = [NSMutableArray array];
        [_runningRuns addObject:run];
    }
    [run start];
#endif
}

#if !ISH_LINUX
- (void)runDidFinish:(ISHCommandRun *)run {
    @synchronized (self) {
        [_runningRuns removeObjectIdenticalTo:run];
    }
}
#endif

@end

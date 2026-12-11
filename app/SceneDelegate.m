//
//  SceneDelegate.m
//  iSH
//
//  Created by Theodore Dubois on 10/26/19.
//

#import "SceneDelegate.h"
#import "AboutViewController.h"

TerminalViewController *currentTerminalViewController = NULL;

@interface SceneDelegate ()

@property NSString *terminalUUID;
@property BOOL deferredSessionStart;

@end

static NSString *const TerminalUUID = @"TerminalUUID";

@implementation SceneDelegate

- (void)scene:(UIScene *)scene willConnectToSession:(UISceneSession *)session options:(UISceneConnectionOptions *)connectionOptions {
    if ([NSUserDefaults.standardUserDefaults boolForKey:@"recovery"]) {
        UINavigationController *vc = [[UIStoryboard storyboardWithName:@"About" bundle:nil] instantiateInitialViewController];
        AboutViewController *avc = (AboutViewController *) vc.topViewController;
        avc.recoveryMode = YES;
        self.window.rootViewController = vc;
        return;
    }

    TerminalViewController *vc = (TerminalViewController *) self.window.rootViewController;
    vc.sceneSession = session;
    if (session.stateRestorationActivity != nil) {
        self.terminalUUID = session.stateRestorationActivity.userInfo[TerminalUUID];
    }
    // A scene can be connected while the app is in the background, for instance
    // when the system launches us to run a Shortcuts action. Don't start a
    // session, and a web view with it, until the scene is really shown.
    if (UIApplication.sharedApplication.applicationState == UIApplicationStateBackground) {
        self.deferredSessionStart = YES;
        return;
    }
    [self startSessionIfNeededOnViewController:vc];
}

- (void)startSessionIfNeededOnViewController:(TerminalViewController *)vc {
    if (self.terminalUUID != nil) {
        NSUUID *uuid = [[NSUUID alloc] initWithUUIDString:self.terminalUUID];
        self.terminalUUID = nil;
        if (uuid != nil) {
            [vc reconnectSessionFromTerminalUUID:uuid];
            return;
        }
    }
    [vc startNewSession];
}

- (NSUserActivity *)stateRestorationActivityForScene:(UIScene *)scene {
    NSUserActivity *activity = [[NSUserActivity alloc] initWithActivityType:@"app.ish.scene"];
    TerminalViewController *vc = (TerminalViewController *) self.window.rootViewController;
    if ([vc isKindOfClass:TerminalViewController.class]) {
        self.terminalUUID = vc.sessionTerminalUUID.UUIDString;
        if (self.terminalUUID != nil) {
            [activity addUserInfoEntriesFromDictionary:@{TerminalUUID: self.terminalUUID}];
        }
    }
    return activity;
}

- (void)sceneDidBecomeActive:(UIScene *)scene {
    TerminalViewController *terminalViewController = (TerminalViewController *) self.window.rootViewController;;
    currentTerminalViewController = terminalViewController;
    if (self.deferredSessionStart) {
        self.deferredSessionStart = NO;
        [self startSessionIfNeededOnViewController:terminalViewController];
    }
}

- (void)sceneWillResignActive:(UIScene *)scene {
    TerminalViewController *terminalViewController = (TerminalViewController *) self.window.rootViewController;

    if (currentTerminalViewController == terminalViewController) {
        currentTerminalViewController = NULL;
    }
}

@end

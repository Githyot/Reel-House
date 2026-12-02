// iOS only (Objective-C++, compiled by the IOS branch of CMakeLists.txt): the safe area of the app's window (notch,
// home indicator) and the idle timer, for Platform (platform.cpp).
#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import <AVFoundation/AVFoundation.h>
#include <QMarginsF>

static UIWindow *reelhouseKeyWindow() {
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if (![scene isKindOfClass:[UIWindowScene class]]) continue;
        for (UIWindow *w in ((UIWindowScene *)scene).windows)
            if (w.isKeyWindow) return w;
        if (((UIWindowScene *)scene).windows.count) return ((UIWindowScene *)scene).windows.firstObject;
    }
    return nil;
}

QMarginsF reelhouseIosSafeArea() {
    UIWindow *w = reelhouseKeyWindow();
    if (!w) return QMarginsF();
    const UIEdgeInsets i = w.safeAreaInsets;  // points = Qt's logical pixels
    return QMarginsF(i.left, i.top, i.right, i.bottom);
}

void reelhouseIosKeepScreenOn(bool on) {
    UIApplication.sharedApplication.idleTimerDisabled = on ? YES : NO;
}

// Landscape while a video plays. Qt's view controller allows every orientation of Info.plist, so the phone would turn
// back to portrait as soon as it is held upright: its supportedInterfaceOrientations is replaced (once) by one that
// answers the mask chosen here, then iOS is asked to turn the screen.
static UIInterfaceOrientationMask reelhouseMask = UIInterfaceOrientationMaskAllButUpsideDown;

static void reelhousePatchOrientations(UIViewController *vc) {
    // alloc/init, kept for the life of the app: this file is built without ARC, so [NSMutableSet set] was autoreleased
    // and freed at the end of the first run-loop turn; the second call (closing the player) used freed memory and the
    // app died
    static NSMutableSet<Class> *patched = [[NSMutableSet alloc] init];
    Class c = [vc class];
    if ([patched containsObject:c]) return;
    [patched addObject:c];
    IMP imp = imp_implementationWithBlock(^UIInterfaceOrientationMask(id) { return reelhouseMask; });
    class_replaceMethod(c, @selector(supportedInterfaceOrientations), imp, "Q@:");
}

void reelhouseIosLandscape(bool on) {
    dispatch_async(dispatch_get_main_queue(), ^{
        reelhouseMask = on ? UIInterfaceOrientationMaskLandscape : UIInterfaceOrientationMaskAllButUpsideDown;
        UIWindow *w = reelhouseKeyWindow();
        UIViewController *vc = w.rootViewController;
        if (vc) reelhousePatchOrientations(vc);
        if (@available(iOS 16.0, *)) {
            [vc setNeedsUpdateOfSupportedInterfaceOrientations];
            UIWindowScene *scene = w.windowScene;
            if (!scene) return;
            UIWindowSceneGeometryPreferencesIOS *prefs = [[UIWindowSceneGeometryPreferencesIOS alloc]
                initWithInterfaceOrientations:(on ? UIInterfaceOrientationMaskLandscape : UIInterfaceOrientationMaskPortrait)];
            [scene requestGeometryUpdateWithPreferences:prefs errorHandler:^(NSError *) {}];
        } else {
            [UIDevice.currentDevice setValue:@(on ? UIInterfaceOrientationLandscapeRight : UIInterfaceOrientationPortrait) forKey:@"orientation"];
            [UIViewController attemptRotationToDeviceOrientation];
        }
    });
}

// The sound plays like a media app's (Playback): with the ring / silent switch on silent too (the lessons' sounds were
// silent then), and it does not stop when the screen locks during a video.
void reelhouseIosAudioSession() {
    AVAudioSession *a = [AVAudioSession sharedInstance];
    [a setCategory:AVAudioSessionCategoryPlayback mode:AVAudioSessionModeDefault options:0 error:nil];
    [a setActive:YES error:nil];
}

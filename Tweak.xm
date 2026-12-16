#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>

static void UHShowLoadedBanner(void) {
    dispatch_async(dispatch_get_main_queue(), ^{
        UIWindow *keyWin = nil;
        if (@available(iOS 13.0, *)) {
            for (UIScene *scene in [UIApplication sharedApplication].connectedScenes) {
                if ([scene isKindOfClass:[UIWindowScene class]] &&
                    scene.activationState == UISceneActivationStateForegroundActive) {
                    UIWindowScene *ws = (UIWindowScene *)scene;
                    for (UIWindow *w in ws.windows) {
                        if (w.isKeyWindow) {
                            keyWin = w;
                            break;
                        }
                    }
                    if (!keyWin) keyWin = ws.windows.firstObject;
                    break;
                }
            }
        }
        if (!keyWin) {
            keyWin = [UIApplication sharedApplication].keyWindow ?: [UIApplication sharedApplication].windows.firstObject;
        }
        UIViewController *root = keyWin.rootViewController;
        while (root.presentedViewController) {
            root = root.presentedViewController;
        }
        if (root) {
            UIAlertController *ac = [UIAlertController alertControllerWithTitle:@"KS Loaded"
                                                                     message:@"Dylib nạp thành công trên Urban Heat!"
                                                              preferredStyle:UIAlertControllerStyleAlert];
            [ac addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:nil]];
            [root presentViewController:ac animated:YES completion:nil];
        }
    });
}

%ctor {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(4.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        UHShowLoadedBanner();
    });
}

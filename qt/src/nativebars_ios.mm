// iOS only, built with ARC (-fobjc-arc, see CMakeLists.txt): the tab bar and the top buttons drawn by UIKit over the
// Qt view, so they are Apple's own Liquid Glass (UIGlassEffect, iOS 26) and not a copy. QML (NativeBars.qml) keeps its
// own bar for the layout and tells this file where the native pieces go, what they show and when they hide (a sheet
// over them, the player, the reader). A tap comes back to QML through Platform (nativeTab / nativeButton).
// Built with an older SDK or run on an older iOS, the same pieces use the system chrome blur instead.
#import <UIKit/UIKit.h>
#import <objc/message.h>
#include <QJsonDocument>
#include <QColor>
#include <QString>
#include <QVariantList>
#include <QVariantMap>
#include <functional>
#include <memory>

static std::function<void(const QString &)> rhTabTap;
static std::function<void(const QString &)> rhButtonTap;

static NSString *ns(const QString &s) { return s.toNSString(); }

static UIColor *uiColor(const QVariant &v, UIColor *fallback) {
    const QColor c(v.toString());
    if (!c.isValid()) return fallback;
    return [UIColor colorWithRed:c.redF() green:c.greenF() blue:c.blueF() alpha:c.alphaF()];
}

static UIWindow *rhWindow() {
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if (![scene isKindOfClass:[UIWindowScene class]]) continue;
        for (UIWindow *w in ((UIWindowScene *)scene).windows)
            if (w.isKeyWindow) return w;
        if (((UIWindowScene *)scene).windows.count) return ((UIWindowScene *)scene).windows.firstObject;
    }
    return nil;
}

// Apple's Liquid Glass when the system has it (looked up at run time, so the file also builds with an older SDK).
static UIVisualEffect *rhGlass(BOOL interactive, UIColor *tint) {
    Class glass = NSClassFromString(@"UIGlassEffect");
    if (glass) {
        UIVisualEffect *e = [[glass alloc] init];
        if (interactive && [e respondsToSelector:NSSelectorFromString(@"setInteractive:")]) [e setValue:@YES forKey:@"interactive"];
        if (tint && [e respondsToSelector:NSSelectorFromString(@"setTintColor:")]) [e setValue:tint forKey:@"tintColor"];
        return e;
    }
    return [UIBlurEffect effectWithStyle:UIBlurEffectStyleSystemChromeMaterial];
}

// Apple's own menu from [{id, label, symbol, checked, sep, menu: [...]}]: "sep" splits the list into groups, an entry
// with "menu" is a submenu; choosing an entry calls `pick` with its id.
static UIMenu *rhMenu(NSString *title, const QVariantList &items, void (^pick)(NSString *)) {
    NSMutableArray<UIMenuElement *> *groups = [NSMutableArray array];
    NSMutableArray<UIMenuElement *> *cur = [NSMutableArray array];
    auto flush = [&]() {
        if (!cur.count) return;
        [groups addObject:[UIMenu menuWithTitle:@"" image:nil identifier:nil options:UIMenuOptionsDisplayInline children:[cur copy]]];
        cur = [NSMutableArray array];
    };
    for (const QVariant &v : items) {
        const QVariantMap m = v.toMap();
        if (m.value("sep").toBool()) { flush(); continue; }
        NSString *label = m.value("label").toString().toNSString();
        const QString sym = m.value("symbol").toString();
        UIImage *img = sym.isEmpty() ? nil : [UIImage systemImageNamed:sym.toNSString()];
        if (m.contains("menu")) {
            UIMenu *sub = rhMenu(label, m.value("menu").toList(), pick);
            [cur addObject:[UIMenu menuWithTitle:label image:img identifier:nil options:0 children:sub.children]];
            continue;
        }
        NSString *key = m.value("id").toString().toNSString();
        UIAction *a = [UIAction actionWithTitle:label image:img identifier:nil handler:^(__kindof UIAction *) { pick(key); }];
        if (m.value("checked").toBool()) a.state = UIMenuElementStateOn;
        [cur addObject:a];
    }
    flush();
    if (groups.count == 1) return [UIMenu menuWithTitle:title children:((UIMenu *)groups.firstObject).children];
    return [UIMenu menuWithTitle:title children:groups];
}

static BOOL rhHasGlass() { return NSClassFromString(@"UIGlassEffect") != nil; }

static void rhRound(UIView *v, CGFloat r) {
    v.layer.cornerRadius = r;
    v.layer.cornerCurve = kCACornerCurveContinuous;
    v.clipsToBounds = !rhHasGlass();   // the glass draws its own edge (and its light) a little past the shape
}

// iOS 26: the glass takes its shape from the view's cornerConfiguration. With only layer.cornerRadius UIKit redraws
// the glass as a plain rectangle while the view changes (a resize, a new set of tabs when the mode changes, shown
// again): HP saw the tab bar turn into a square box between modes. A capsule configuration keeps it round at every
// size. Looked up at run time, so an older SDK still builds.
static NSString *rhCapsule(UIView *v, CGFloat r) {
    rhRound(v, r);
    Class cc = NSClassFromString(@"UICornerConfiguration");
    SEL setSel = NSSelectorFromString(@"setCornerConfiguration:");
    if (!cc || ![v respondsToSelector:setSel]) return @"none (no UICornerConfiguration)";
    for (NSString *n in @[@"capsuleConfiguration", @"capsule"]) {
        SEL s = NSSelectorFromString(n);
        if (![cc respondsToSelector:s]) continue;
        id conf = ((id (*)(id, SEL))objc_msgSend)(cc, s);
        if (!conf) continue;
        ((void (*)(id, SEL, id))objc_msgSend)(v, setSel, conf);
        return [@"capsule via " stringByAppendingString:n];
    }
    return @"none (no capsule factory)";
}

@interface RHNativeBars : NSObject
@property (nonatomic, strong) UIVisualEffectView *tabGlass;
@property (nonatomic, strong) UIView *tabDrop;
// Search as its own glass circle beside the bar, like Apple's tab bar with a search tab (iOS 26, Apple Music)
@property (nonatomic, strong) UIVisualEffectView *searchGlass;
@property (nonatomic, strong) UIButton *searchButton;
@property (nonatomic, copy) NSString *searchCfg;
@property (nonatomic, strong) NSMutableArray<UIButton *> *tabButtons;
@property (nonatomic, strong) NSArray<NSString *> *tabIds;
@property (nonatomic, copy) NSString *tabKey;
// what each tab button shows and its menu, so an unchanged button is not configured again (SF Symbol lookups on the
// main thread on every sync were a source of lag, and froze a mode switch for seconds in the simulator)
@property (nonatomic, strong) NSMutableDictionary<NSNumber *, NSString *> *tabCfg;
@property (nonatomic, strong) NSMutableDictionary<NSNumber *, NSString *> *tabMenuKey;
@property (nonatomic, strong) NSMutableDictionary<NSString *, UIButton *> *buttons;
@end

@implementation RHNativeBars

+ (instancetype)shared {
    static RHNativeBars *s = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ s = [[RHNativeBars alloc] init]; s.tabButtons = [NSMutableArray array]; s.buttons = [NSMutableDictionary dictionary]; s.tabCfg = [NSMutableDictionary dictionary]; s.tabMenuKey = [NSMutableDictionary dictionary]; });
    return s;
}

- (UIView *)host {
    UIWindow *w = rhWindow();
    return w.rootViewController.view ?: w;
}

- (void)searchTapped:(UIButton *)b {
    if (rhTabTap) rhTabTap(QStringLiteral("search"));
}

// the search circle: shown at spec.search {x, y, w, h, label, symbol, sel}, hidden without it
- (void)applySearch:(const QVariantMap &)spec host:(UIView *)host visible:(bool)visible {
    const QVariantMap m = spec.value("search").toMap();
    if (!self.searchGlass) {
        self.searchGlass = [[UIVisualEffectView alloc] initWithEffect:rhGlass(NO, nil)];
        self.searchGlass.accessibilityIdentifier = @"reelhouse.search";
        rhCapsule(self.searchGlass, 31);
        self.searchButton = [UIButton buttonWithType:UIButtonTypeSystem];
        [self.searchButton addTarget:self action:@selector(searchTapped:) forControlEvents:UIControlEventTouchUpInside];
        [self.searchGlass.contentView addSubview:self.searchButton];
    }
    if (self.searchGlass.superview != host) [host addSubview:self.searchGlass];
    else [host bringSubviewToFront:self.searchGlass];
    if (!visible || m.isEmpty()) { self.searchGlass.hidden = YES; return; }
    const CGRect f = CGRectMake(m.value("x").toDouble(), m.value("y").toDouble(), m.value("w").toDouble(), m.value("h").toDouble());
    [UIView performWithoutAnimation:^{
        self.searchGlass.frame = f;
        self.searchGlass.layer.cornerRadius = f.size.height / 2;
        self.searchButton.frame = self.searchGlass.bounds;
        [self.searchGlass layoutIfNeeded];
    }];
    const bool dark = spec.value("dark").toBool();
    self.searchGlass.overrideUserInterfaceStyle = dark ? UIUserInterfaceStyleDark : UIUserInterfaceStyleLight;
    const bool sel = m.value("sel").toBool();
    NSString *cfg = [NSString stringWithFormat:@"%@|%d|%@|%@", ns(m.value("symbol").toString()), sel, ns(spec.value("accent").toString()), ns(spec.value("ink").toString())];
    if (![cfg isEqualToString:self.searchCfg]) {
        UIButtonConfiguration *c = [UIButtonConfiguration plainButtonConfiguration];
        c.image = [UIImage systemImageNamed:ns(m.value("symbol").toString())
                          withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:22 weight:sel ? UIImageSymbolWeightSemibold : UIImageSymbolWeightMedium]];
        c.baseForegroundColor = sel ? uiColor(spec.value("accent"), UIColor.systemBlueColor) : uiColor(spec.value("ink"), UIColor.labelColor);
        self.searchButton.configuration = c;
        self.searchButton.accessibilityLabel = ns(m.value("label").toString());
        self.searchCfg = cfg;
    }
    self.searchGlass.hidden = NO;
}

- (void)tabTapped:(UIButton *)b {
    if (b.tag >= 0 && b.tag < (NSInteger)self.tabIds.count && rhTabTap) rhTabTap(QString::fromNSString(self.tabIds[b.tag]));
}

- (void)buttonTapped:(UIButton *)b {
    for (NSString *key in self.buttons)
        if (self.buttons[key] == b && rhButtonTap) { rhButtonTap(QString::fromNSString(key)); return; }
}

static UIButtonConfiguration *rhTabConfig(NSString *label, NSString *symbol, UIColor *ink, BOOL sel) {
    UIButtonConfiguration *c = [UIButtonConfiguration plainButtonConfiguration];
    UIImageSymbolConfiguration *sc = [UIImageSymbolConfiguration configurationWithPointSize:21 weight:sel ? UIImageSymbolWeightSemibold : UIImageSymbolWeightRegular];
    c.image = [UIImage systemImageNamed:symbol withConfiguration:sc] ?: [UIImage systemImageNamed:@"circle" withConfiguration:sc];
    c.imagePlacement = NSDirectionalRectEdgeTop;
    c.imagePadding = 3;
    c.contentInsets = NSDirectionalEdgeInsetsMake(4, 0, 2, 0);
    c.baseForegroundColor = ink;
    NSDictionary *attrs = @{ NSFontAttributeName: [UIFont systemFontOfSize:10 weight:sel ? UIFontWeightSemibold : UIFontWeightMedium],
                             NSForegroundColorAttributeName: ink };
    c.attributedTitle = [[NSAttributedString alloc] initWithString:label attributes:attrs];
    c.titleLineBreakMode = NSLineBreakByTruncatingTail;
    return c;
}

- (void)applyTab:(const QVariantMap &)spec {
    UIView *host = [self host];
    if (!host) return;
    const bool visible = spec.value("visible").toBool();
    if (!self.tabGlass) {
        self.tabGlass = [[UIVisualEffectView alloc] initWithEffect:rhGlass(NO, nil)];
        self.tabGlass.layer.shadowColor = UIColor.blackColor.CGColor;
        self.tabGlass.layer.shadowOpacity = rhHasGlass() ? 0 : 0.18;
        self.tabGlass.layer.shadowRadius = 16;
        self.tabGlass.layer.shadowOffset = CGSizeMake(0, 6);
        self.tabDrop = [[UIView alloc] init];
        self.tabDrop.userInteractionEnabled = NO;
        [self.tabGlass.contentView addSubview:self.tabDrop];
        self.tabGlass.accessibilityIdentifier = @"reelhouse.tabbar";
        NSLog(@"reelhouse: tab bar glass corners: %@", rhCapsule(self.tabGlass, 31));
    }
    if (self.tabGlass.superview != host) [host addSubview:self.tabGlass];
    else [host bringSubviewToFront:self.tabGlass];
    [self applySearch:spec host:host visible:visible];
    if (!visible) { self.tabGlass.hidden = YES; return; }

    // shape and place first, then show: never a frame of the glass at an old size or without its corners
    const CGRect frame = CGRectMake(spec.value("x").toDouble(), spec.value("y").toDouble(), spec.value("w").toDouble(), spec.value("h").toDouble());
    const bool moved = !CGRectEqualToRect(self.tabGlass.frame, frame);
    [UIView performWithoutAnimation:^{
        self.tabGlass.frame = frame;
        self.tabGlass.layer.cornerRadius = frame.size.height / 2;
        [self.tabGlass layoutIfNeeded];
    }];
    const bool dark = spec.value("dark").toBool();
    const UIUserInterfaceStyle style = dark ? UIUserInterfaceStyleDark : UIUserInterfaceStyleLight;
    if (self.tabGlass.overrideUserInterfaceStyle != style) self.tabGlass.overrideUserInterfaceStyle = style;
    self.tabGlass.hidden = NO;
    UIColor *accent = uiColor(spec.value("accent"), UIColor.systemBlueColor);
    UIColor *dim = uiColor(spec.value("ink"), UIColor.labelColor);

    const QVariantList items = spec.value("items").toList();
    NSMutableArray<NSString *> *ids = [NSMutableArray array];
    QString key;
    for (const QVariant &it : items) {
        const QVariantMap m = it.toMap();
        [ids addObject:ns(m.value("id").toString())];
        key += m.value("id").toString() + "|" + m.value("label").toString() + "|" + m.value("symbol").toString() + ";";
    }
    if (![self.tabKey isEqualToString:ns(key)]) {
        // keep the buttons that are there (only add or drop the difference): a menu that is closing morphs back into
        // its button, and must find it in place
        while (self.tabButtons.count > ids.count) {
            [self.tabButtons.lastObject removeFromSuperview];
            [self.tabButtons removeLastObject];
        }
        while (self.tabButtons.count < ids.count) {
            UIButton *b = [UIButton buttonWithType:UIButtonTypeSystem];
            b.tag = (NSInteger)self.tabButtons.count;
            [b addTarget:self action:@selector(tabTapped:) forControlEvents:UIControlEventTouchUpInside];
            [self.tabGlass.contentView addSubview:b];
            [self.tabButtons addObject:b];
        }
        self.tabKey = ns(key);
        self.tabIds = ids;
    }

    const CGFloat side = spec.value("inset", 6).toDouble();
    const CGFloat cellW = ids.count ? (frame.size.width - 2 * side) / ids.count : 0;
    CGRect selRect = CGRectNull;
    for (NSUInteger i = 0; i < ids.count; ++i) {
        const QVariantMap m = items.at(int(i)).toMap();
        const bool sel = m.value("sel").toBool();
        UIButton *b = self.tabButtons[i];
        b.frame = CGRectMake(side + i * cellW, 0, cellW, frame.size.height);
        NSString *cfgKey = [NSString stringWithFormat:@"%@|%@|%d|%@|%@", ns(m.value("label").toString()), ns(m.value("symbol").toString()), sel,
                            ns(spec.value("accent").toString()), ns(spec.value("ink").toString())];
        if (![self.tabCfg[@(i)] isEqualToString:cfgKey] || b.configuration == nil) {
            b.configuration = rhTabConfig(ns(m.value("label").toString()), ns(m.value("symbol").toString()), sel ? accent : dim, sel);
            b.accessibilityLabel = ns(m.value("label").toString());
            b.accessibilityTraits = UIAccessibilityTraitButton | (sel ? UIAccessibilityTraitSelected : 0);
            self.tabCfg[@(i)] = cfgKey;
        }
        if (sel) selRect = CGRectInset(b.frame, 3, 5);
        const QVariantList menu = m.value("menu").toList();
        const QString menuKey = QString::fromUtf8(QJsonDocument::fromVariant(menu).toJson(QJsonDocument::Compact));
        if ([self.tabMenuKey[@(i)] isEqualToString:menuKey.toNSString()] && (menu.isEmpty() || b.menu != nil)) {
            // the same menu as before: kept
        } else if (!menu.isEmpty()) {
            self.tabMenuKey[@(i)] = menuKey.toNSString();
            // the choice acts once the menu has closed (it shrinks back into the More button); a mode switch at once
            // rebuilt the bar under the closing menu, which then collapsed as a square box
            b.menu = rhMenu(@"", menu, ^(NSString *key) {
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.45 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                    if (rhTabTap) rhTabTap(QString::fromNSString(key));
                });
            });
            b.showsMenuAsPrimaryAction = YES;
        } else {
            self.tabMenuKey[@(i)] = menuKey.toNSString();
            b.menu = nil;
            b.showsMenuAsPrimaryAction = NO;
        }
    }
    // the selected place: a lighter drop inside the glass that slides from tab to tab
    self.tabDrop.backgroundColor = dark ? [UIColor colorWithWhite:1 alpha:0.14] : [UIColor colorWithWhite:0 alpha:0.07];
    self.tabDrop.layer.cornerCurve = kCACornerCurveContinuous;
    if (CGRectIsNull(selRect)) { self.tabDrop.hidden = YES; return; }
    const bool was = !self.tabDrop.hidden && !CGRectIsEmpty(self.tabDrop.frame);
    self.tabDrop.hidden = NO;
    void (^place)(void) = ^{ self.tabDrop.frame = selRect; self.tabDrop.layer.cornerRadius = selRect.size.height / 2; };
    if (was && !moved)
        [UIView animateWithDuration:0.38 delay:0 usingSpringWithDamping:0.72 initialSpringVelocity:0.4
                            options:UIViewAnimationOptionBeginFromCurrentState animations:place completion:nil];
    else place();
}

- (void)applyButtons:(const QVariantList &)list {
    UIView *host = [self host];
    if (!host) return;
    NSMutableSet<NSString *> *seen = [NSMutableSet set];
    for (const QVariant &v : list) {
        const QVariantMap m = v.toMap();
        NSString *key = ns(m.value("id").toString());
        [seen addObject:key];
        UIButton *b = self.buttons[key];
        if (!b) {
            b = [UIButton buttonWithType:UIButtonTypeSystem];
            [b addTarget:self action:@selector(buttonTapped:) forControlEvents:UIControlEventTouchUpInside];
            self.buttons[key] = b;
        }
        if (b.superview != host) [host addSubview:b];
        else [host bringSubviewToFront:b];
        const bool visible = m.value("visible").toBool();
        b.hidden = !visible;
        if (!visible) continue;
        const bool dark = m.value("dark").toBool();
        b.overrideUserInterfaceStyle = dark ? UIUserInterfaceStyleDark : UIUserInterfaceStyleLight;
        UIButtonConfiguration *c = nil;
        SEL glassSel = NSSelectorFromString(@"glassButtonConfiguration");
        if ([UIButtonConfiguration respondsToSelector:glassSel]) {
            IMP imp = [UIButtonConfiguration methodForSelector:glassSel];
            c = ((UIButtonConfiguration *(*)(id, SEL))imp)([UIButtonConfiguration class], glassSel);
        } else {
            c = [UIButtonConfiguration grayButtonConfiguration];
        }
        c.cornerStyle = UIButtonConfigurationCornerStyleCapsule;
        c.baseForegroundColor = uiColor(m.value("ink"), UIColor.labelColor);
        const QString symbol = m.value("symbol").toString();
        if (!symbol.isEmpty()) {
            const double ps = m.value("symbolSize", 15).toDouble();
            c.image = [UIImage systemImageNamed:ns(symbol) withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:ps weight:UIImageSymbolWeightMedium]];
            c.imagePadding = 5;
            c.imagePlacement = m.value("symbolRight").toBool() ? NSDirectionalRectEdgeTrailing : NSDirectionalRectEdgeLeading;
        }
        const QString title = m.value("title").toString();
        if (!title.isEmpty())
            c.attributedTitle = [[NSAttributedString alloc] initWithString:ns(title)
                attributes:@{ NSFontAttributeName: [UIFont systemFontOfSize:15 weight:UIFontWeightSemibold] }];
        else
            c.attributedTitle = nil;
        c.contentInsets = NSDirectionalEdgeInsetsMake(0, title.isEmpty() ? 0 : 12, 0, title.isEmpty() ? 0 : 12);
        b.accessibilityLabel = ns(m.value("label").toString());
        const QVariantList menu = m.value("menu").toList();
        if (!menu.isEmpty()) {
            b.menu = rhMenu(@"", menu, ^(NSString *k) {
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.45 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                    if (rhButtonTap) rhButtonTap(QString::fromNSString(k));
                });
            });
            b.showsMenuAsPrimaryAction = YES;
        } else {
            b.menu = nil;
            b.showsMenuAsPrimaryAction = NO;
        }
        c.titleLineBreakMode = NSLineBreakByTruncatingTail;
        b.configuration = c;
        // never narrower than what it shows (the glass button's padding is wider than the QML one's): one line, grown
        // towards the left from its right edge, like the header's action row
        const CGFloat h = m.value("h").toDouble(), w0 = m.value("w").toDouble();
        const CGSize fit = [b sizeThatFits:CGSizeMake(CGFLOAT_MAX, h)];
        const CGFloat w = MAX(MAX(w0, h), ceil(fit.width));
        b.frame = CGRectMake(m.value("x").toDouble() + w0 - w, m.value("y").toDouble(), w, h);
        b.titleLabel.numberOfLines = 1;
    }
    for (NSString *key in self.buttons.allKeys)
        if (![seen containsObject:key]) { [self.buttons[key] removeFromSuperview]; [self.buttons removeObjectForKey:key]; }
}

@end

bool reelhouseIosHasGlass() { return rhHasGlass(); }

void reelhouseIosTabBar(const QVariantMap &spec, std::function<void(const QString &)> onTap) {
    rhTabTap = std::move(onTap);
    [[RHNativeBars shared] applyTab:spec];
}

void reelhouseIosButtons(const QVariantList &spec, std::function<void(const QString &)> onTap) {
    rhButtonTap = std::move(onTap);
    [[RHNativeBars shared] applyButtons:spec];
}

// A context menu (AppMenu.qml) as the iPhone's own action sheet: the entries, then Cancel. `onPick` gets the index of
// the chosen entry (in `items`), or -1 for Cancel.
void reelhouseIosActionSheet(const QString &title, const QVariantList &items, std::function<void(int)> onPick) {
    UIWindow *w = rhWindow();
    UIViewController *vc = w.rootViewController;
    while (vc.presentedViewController) vc = vc.presentedViewController;
    if (!vc) { onPick(-1); return; }
    auto pick = std::make_shared<std::function<void(int)>>(std::move(onPick));
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:(title.isEmpty() ? nil : title.toNSString())
                                                                message:nil preferredStyle:UIAlertControllerStyleActionSheet];
    NSString *cancel = @"Cancel";
    for (int i = 0; i < items.size(); ++i) {
        const QVariantMap m = items.at(i).toMap();
        if (m.contains("cancel")) { cancel = m.value("cancel").toString().toNSString(); continue; }
        if (m.value("sep").toBool()) continue;
        NSString *label = m.value("label").toString().toNSString();
        if (m.value("checked").toBool()) label = [@"✓ " stringByAppendingString:label];
        UIAlertAction *a = [UIAlertAction actionWithTitle:label
                                                    style:(m.value("destructive").toBool() ? UIAlertActionStyleDestructive : UIAlertActionStyleDefault)
                                                  handler:^(UIAlertAction *) { (*pick)(i); }];
        a.enabled = m.value("enabled", true).toBool();
        [ac addAction:a];
    }
    [ac addAction:[UIAlertAction actionWithTitle:cancel
                                           style:UIAlertActionStyleCancel handler:^(UIAlertAction *) { (*pick)(-1); }]];
    ac.popoverPresentationController.sourceView = vc.view;
    ac.popoverPresentationController.sourceRect = CGRectMake(CGRectGetMidX(vc.view.bounds), CGRectGetMaxY(vc.view.bounds) - 80, 1, 1);
    [vc presentViewController:ac animated:YES completion:nil];
}

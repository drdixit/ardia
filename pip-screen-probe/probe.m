#import <AppKit/AppKit.h>
#import <objc/runtime.h>
#include <dlfcn.h>
#include <execinfo.h>
#include <pthread.h>
#include <stdatomic.h>
#include <unistd.h>
static _Atomic int delayMs = 0, armed = 0;
static NSMutableDictionary *counts;
static NSLock *lock;
static FILE *out;
static NSMutableArray *scopes;
static NSString *Caller(void) {
  void *pc[60]; int n = backtrace(pc, 60);
  for (int i = 1; i < n; i++) {
    Dl_info d; if (!dladdr(pc[i], &d) || !d.dli_fname) continue;
    NSString *f = [@(d.dli_fname) lastPathComponent];
    if ([f isEqual:@"probe.dylib"]) continue;
    if ([f hasPrefix:@"Chromium"] || [f.lowercaseString hasPrefix:@"ardia"] || [f hasPrefix:@"libardia"]) return f;
  }
  return @"macOS";
}
static void Ask(const char *what) {
  if (!atomic_load(&armed)) return;
  BOOL main = pthread_main_np();
  NSString *scope = main && scopes.count ? [scopes componentsJoinedByString:@" > "] : Caller();
  NSString *key = [NSString stringWithFormat:@"%@ | %s | %@", main ? @"main" : @"worker", what, scope];
  [lock lock]; counts[key] = @([counts[key] intValue] + 1); [lock unlock];
  int ms = atomic_load(&delayMs);
  if (ms) usleep(ms * 1000);
}
static void HookVisible(void) {
  Method m = class_getInstanceMethod(NSScreen.class, @selector(visibleFrame));
  NSRect (*orig)(id, SEL) = (NSRect(*)(id, SEL))method_getImplementation(m);
  method_setImplementation(m, imp_implementationWithBlock(^NSRect(id s) { Ask("visibleFrame"); return orig(s, @selector(visibleFrame)); }));
}
static void Scope(Class c, NSString *name) {
  SEL sel = NSSelectorFromString(name);
  Method m = class_getInstanceMethod(c, sel);
  if (!m) { fprintf(out, "no method %s\n", name.UTF8String); return; }
  void (*orig)(id, SEL) = (void (*)(id, SEL))method_getImplementation(m);
  method_setImplementation(m, imp_implementationWithBlock(^(id s) {
    [scopes addObject:[@"PiP " stringByAppendingString:name]];
    NSString *key = [NSString stringWithFormat:@"calls of PiP %@", name];
    if (atomic_load(&armed)) { [lock lock]; counts[key] = @([counts[key] intValue] + 1); [lock unlock]; }
    orig(s, sel); [scopes removeLastObject];
  }));
}
static void ScopeEvent(Class c, NSString *name) {
  SEL sel = NSSelectorFromString(name);
  Method m = class_getInstanceMethod(c, sel);
  void (*orig)(id, SEL, id) = (void (*)(id, SEL, id))method_getImplementation(m);
  method_setImplementation(m, imp_implementationWithBlock(^(id s, id e) {
    [scopes addObject:[@"PiP " stringByAppendingString:name]];
    NSString *key = [NSString stringWithFormat:@"calls of PiP %@", name];
    if (atomic_load(&armed)) { [lock lock]; counts[key] = @([counts[key] intValue] + 1); [lock unlock]; }
    orig(s, sel, e); [scopes removeLastObject];
  }));
}
static void ScopeConstrain(Class c) {
  SEL sel = @selector(constrainFrameRect:toScreen:);
  Method m = class_getInstanceMethod(c, sel);
  NSRect (*orig)(id, SEL, NSRect, id) = (NSRect(*)(id, SEL, NSRect, id))method_getImplementation(m);
  class_replaceMethod(c, sel, imp_implementationWithBlock(^NSRect(NSWindow *s, NSRect r, id screen) {
    [scopes addObject:@"window constrainFrameRect"];
    NSRect a = orig(s, sel, r, screen); [scopes removeLastObject]; return a;
  }), method_getTypeEncoding(m));
}
static double Now(void) { return CFAbsoluteTimeGetCurrent(); }
static NSWindow *Pip(void) {
  Class c = NSClassFromString(@"ArdiaPiPController");
  for (NSWindow *w in NSApp.windows)
    if (w.visible && ((id (*)(id, SEL, id))[c methodForSelector:@selector(forWindow:)])(c, @selector(forWindow:), w)) return w;
  return nil;
}
static NSString *Frames(void) {
  __block NSString *s;
  dispatch_sync(dispatch_get_main_queue(), ^{ NSWindow *w = Pip(); NSScreen *k = NSScreen.screens.firstObject;
    s = [NSString stringWithFormat:@"pip=%@ visible=%@", w ? NSStringFromRect(w.frame) : @"none", NSStringFromRect(k.visibleFrame)]; });
  return s;
}
static void Round(int ms, NSString *label, void (^trigger)(void)) {
  NSString *before = Frames();
  [lock lock]; [counts removeAllObjects]; [lock unlock];
  atomic_store(&delayMs, ms); atomic_store(&armed, 1);
  double t0 = Now();
  trigger();
  double quiet = [label hasPrefix:@"dock"] || [label hasPrefix:@"mode"] ? 6 : 2.5, worst = 0, end = t0 + quiet;
  while (Now() < end) {
    dispatch_semaphore_t s = dispatch_semaphore_create(0); double a = Now();
    dispatch_async(dispatch_get_main_queue(), ^{ dispatch_semaphore_signal(s); });
    dispatch_semaphore_wait(s, dispatch_time(DISPATCH_TIME_NOW, 90 * NSEC_PER_SEC));
    double w = Now() - a; if (w > worst) worst = w;
    if (w > .15) end = Now() + quiet;
    usleep(20000);
  }
  atomic_store(&armed, 0); atomic_store(&delayMs, 0);
  [lock lock]; NSDictionary *c = [counts copy]; [lock unlock];
  fprintf(out, "ROUND %s late_ms=%d longest_main_wait_s=%.3f\n   before %s\n   after  %s\n", label.UTF8String, ms, worst, before.UTF8String, Frames().UTF8String);
  for (NSString *k in [c.allKeys sortedArrayUsingSelector:@selector(compare:)]) fprintf(out, "   %3d  %s\n", [c[k] intValue], k.UTF8String);
  fflush(out);
}
static CGDisplayModeRef gFirst;
static void Mode(BOOL back) {
  CGDirectDisplayID d = CGMainDisplayID();
  if (!gFirst) gFirst = CGDisplayCopyDisplayMode(d);
  CGDisplayModeRef pick = back ? gFirst : NULL;
  NSArray *all = CFBridgingRelease(CGDisplayCopyAllDisplayModes(d, NULL));
  if (!back) for (id m in all) if (CGDisplayModeGetWidth((__bridge CGDisplayModeRef)m) > CGDisplayModeGetWidth(gFirst)) { pick = (__bridge CGDisplayModeRef)m; break; }
  CGError e = pick ? CGDisplaySetDisplayMode(d, pick, NULL) : -1;
  fprintf(out, "mode set to %zux%zu of %lu modes: %d\n", pick ? CGDisplayModeGetWidth(pick) : 0, pick ? CGDisplayModeGetHeight(pick) : 0, (unsigned long)all.count, e);
}
static void *Run(void *u) { @autoreleasepool {
  __block NSWindow *w = nil;
  for (int i = 0; i < 2000 && !w; i++) { usleep(100000); dispatch_sync(dispatch_get_main_queue(), ^{ w = Pip(); }); }
  if (!w) { fprintf(out, "no PiP window\nEND\n"); fflush(out); return NULL; }
  sleep(4);
  dispatch_sync(dispatch_get_main_queue(), ^{
    Class c = NSClassFromString(@"ArdiaPiPController");
    for (NSString *n in @[ @"screenChanged", @"windowMoved", @"settle", @"rescueIfLost" ]) Scope(c, n);
    for (NSString *n in @[ @"swipeBegan:", @"swipeMoved:" ]) ScopeEvent(c, n);
    ScopeConstrain(NSClassFromString(@"NativeWidgetMacFramelessNSWindow"));
    fprintf(out, "PiP open class=%s screens=%lu\n", object_getClassName(w), (unsigned long)NSScreen.screens.count);
  });
  void (^notice)(void) = ^{ dispatch_async(dispatch_get_main_queue(), ^{ [NSNotificationCenter.defaultCenter postNotificationName:NSApplicationDidChangeScreenParametersNotification object:NSApp]; }); };
  void (^left)(void) = ^{ system("defaults write com.apple.dock orientation -string left; killall Dock"); };
  void (^bottom)(void) = ^{ system("defaults write com.apple.dock orientation -string bottom; killall Dock"); };
  Round(0, @"notice", notice); Round(1000, @"notice", notice); Round(1000, @"notice", notice);
  Round(0, @"dock-left", left); Round(1000, @"dock-bottom", bottom); Round(1000, @"dock-left", left);
  Round(100, @"mode-larger", ^{ Mode(NO); }); Round(100, @"mode-back", ^{ Mode(YES); });
  void (^swipe)(void) = ^{ dispatch_async(dispatch_get_main_queue(), ^{ Class c = NSClassFromString(@"ArdiaPiPController");
    id p = ((id (*)(id, SEL, id))[c methodForSelector:@selector(forWindow:)])(c, @selector(forWindow:), Pip());
    SEL dev = @selector(devSwipe:); ((void (*)(id, SEL, id))[p methodForSelector:dev])(p, dev, @[ @"-60", @"60", @"10", @"pause" ]); }); };
  Round(0, @"swipe-10-steps", swipe); Round(100, @"swipe-10-steps", swipe);
  fprintf(out, "END\n"); fflush(out);
} return NULL; }
__attribute__((constructor)) static void Init(void) {
  const char *log = getenv("PROBE_LOG");
  if (!log || [NSProcessInfo.processInfo.arguments.firstObject containsString:@"Helper"]) return;
  out = fopen(log, "a"); unsetenv("DYLD_INSERT_LIBRARIES"); unsetenv("PROBE_LOG");
  counts = [NSMutableDictionary new]; lock = [NSLock new]; scopes = [NSMutableArray new];
  HookVisible();
  fprintf(out, "START\n"); fflush(out);
  pthread_t t; pthread_create(&t, NULL, Run, NULL);
}

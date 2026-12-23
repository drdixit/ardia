#import <AppKit/AppKit.h>
#import <mach-o/dyld.h>
#import <spawn.h>
#import <sys/wait.h>
extern char **environ;
static NSString *mode; static FILE *out; static double began;
static NSString *readGeneral(void) { return [NSPasteboard.generalPasteboard stringForType:NSPasteboardTypeString]; }
static long behavior(void) { if (@available(macOS 15.4, *)) return (long)NSPasteboard.generalPasteboard.accessBehavior; return -1; }
static void finish(NSString *text) {
  fprintf(out, "ALERT-PROBE %s answered in %.0f ms: %s (behavior %ld)\n", mode.UTF8String, (CFAbsoluteTimeGetCurrent() - began) * 1000,
          !text ? "NO TEXT" : [text isEqual:@"from the phone"] ? "right text" : "OTHER TEXT", behavior());
  fflush(out); _exit(0);
}
static NSString *throughHelper(void) {
  int p[2]; pipe(p); char path[4096]; uint32_t n = sizeof path; _NSGetExecutablePath(path, &n);
  posix_spawn_file_actions_t a; posix_spawn_file_actions_init(&a); posix_spawn_file_actions_adddup2(&a, p[1], 1);
  posix_spawnattr_t at; posix_spawnattr_init(&at); posix_spawnattr_setflags(&at, POSIX_SPAWN_CLOEXEC_DEFAULT);
  char *args[] = {"alert-helper", NULL}; pid_t pid;
  if (posix_spawn(&pid, path, &a, &at, args, environ)) return nil;
  close(p[1]); NSData *d = [[[NSFileHandle alloc] initWithFileDescriptor:p[0] closeOnDealloc:YES] readDataToEndOfFile];
  int st; waitpid(pid, &st, 0); return st == 0 ? [[NSString alloc] initWithData:d encoding:NSUTF8StringEncoding] : nil;
}
static void readNow(void) {
  began = CFAbsoluteTimeGetCurrent();
  if ([mode hasSuffix:@"main"]) { finish(readGeneral()); return; }
  [NSThread detachNewThreadWithBlock:^{ @autoreleasepool { finish([mode hasSuffix:@"helper"] ? throughHelper() : readGeneral()); } }];
}
@interface D : NSObject <NSApplicationDelegate>
@property(strong) NSWindow *w;
@end
@implementation D
- (void)pasteNow:(id)s { fprintf(out, "ALERT-PROBE %s got the paste key\n", mode.UTF8String); fflush(out); readNow(); }
- (void)applicationDidFinishLaunching:(NSNotification *)n {
  NSMenu *bar = [NSMenu new]; NSMenuItem *top = [bar addItemWithTitle:@"Edit" action:nil keyEquivalent:@""];
  NSMenu *edit = [[NSMenu alloc] initWithTitle:@"Edit"]; [edit addItemWithTitle:@"Paste" action:@selector(pasteNow:) keyEquivalent:@"v"].target = self;
  top.submenu = edit; NSApp.mainMenu = bar;
  self.w = [[NSWindow alloc] initWithContentRect:NSMakeRect(200, 200, 400, 200) styleMask:NSWindowStyleMaskTitled backing:NSBackingStoreBuffered defer:NO];
  self.w.title = mode; [self.w makeKeyAndOrderFront:nil]; [NSApp activateIgnoringOtherApps:YES];
  fprintf(out, "ALERT-PROBE %s started (behavior %ld)\n", mode.UTF8String, behavior()); fflush(out);
  if ([mode hasPrefix:@"background"]) dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC), dispatch_get_main_queue(), ^{ readNow(); });
}
@end
int main(int argc, char **argv) { @autoreleasepool {
  if (!strcmp(argv[0], "alert-helper")) {
    NSString *t = readGeneral(); if (!t) return 1; NSData *d = [t dataUsingEncoding:NSUTF8StringEncoding];
    return write(1, d.bytes, d.length) == (ssize_t)d.length ? 0 : 1;
  }
  if (argc < 3) return 64;
  mode = @(argv[1]); out = fopen(argv[2], "a"); [NSApplication sharedApplication];
  static D *d; d = [D new]; NSApp.delegate = d; [NSApp setActivationPolicy:NSApplicationActivationPolicyRegular]; [NSApp run];
} return 0; }

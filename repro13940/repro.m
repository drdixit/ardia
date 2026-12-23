#import <AppKit/AppKit.h>
#import <dlfcn.h>
#import <mach-o/dyld.h>
#import <spawn.h>
#import <stdatomic.h>
#import <sys/wait.h>
extern char **environ;
static NSString *const kMarker = @"com.apple.is-remote-clipboard";
static NSString *const kText = @"public.utf8-plain-text";
static _Atomic double lastBeat;
static _Atomic long tries;
static double now(void) { return CFAbsoluteTimeGetCurrent(); }

@interface Slow : NSObject <NSPasteboardTypeOwner>
@property int delayMs;
@end
@implementation Slow
- (void)pasteboard:(NSPasteboard *)b provideDataForType:(NSString *)t {
  usleep(self.delayMs * 1000);
  [b setString:@"from the phone" forType:t];
}
@end

static int sourceMain(NSString *name, int delayMs) {
  NSPasteboard *b = [NSPasteboard pasteboardWithName:name];
  Slow *owner = [Slow new];
  owner.delayMs = delayMs;
  dispatch_source_t in = dispatch_source_create(DISPATCH_SOURCE_TYPE_READ, 0, 0, dispatch_get_main_queue());
  dispatch_source_set_event_handler(in, ^{
    char c;
    if (read(0, &c, 1) != 1) exit(0);
    [b declareTypes:@[ kText, kMarker ] owner:owner];
    [b setString:@"" forType:kMarker];
    write(1, "r", 1);
  });
  dispatch_resume(in);
  CFRunLoopRun();
  return 0;
}

static NSPasteboard *ownBoard(NSString *name) {
  CFTypeRef (*create)(CFAllocatorRef, CFStringRef) = dlsym(RTLD_DEFAULT, "CFPasteboardCreate");
  SEL wrap = NSSelectorFromString(@"testingPasteboardWithCFPasteboard:");
  if (!create || ![NSPasteboard respondsToSelector:wrap]) { puts("no own board on this macOS"); exit(3); }
  id cf = CFBridgingRelease(create(NULL, (__bridge CFStringRef)name));
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Warc-performSelector-leaks"
  return [NSPasteboard performSelector:wrap withObject:cf];
#pragma clang diagnostic pop
}

static NSString *readBoard(NSPasteboard *b, NSInteger expected) {
  if (b.changeCount != expected) return nil;
  NSString *t = [b stringForType:kText];
  if (!t) t = [b stringForType:@"public.url"];
  return b.changeCount == expected ? t : nil;
}

static const char *selfPath(void) {
  static char p[4096]; uint32_t n = sizeof p;
  if (!p[0]) _NSGetExecutablePath(p, &n);
  return p;
}
static pid_t launch(char *const args[], int in, int out) {
  posix_spawn_file_actions_t a; posix_spawn_file_actions_init(&a);
  posix_spawnattr_t at; posix_spawnattr_init(&at);
  posix_spawnattr_setflags(&at, POSIX_SPAWN_CLOEXEC_DEFAULT);
  if (in >= 0) posix_spawn_file_actions_adddup2(&a, in, 0);
  posix_spawn_file_actions_adddup2(&a, out, 1);
  posix_spawn_file_actions_adddup2(&a, 2, 2);
  pid_t pid; if (posix_spawn(&pid, selfPath(), &a, &at, args, environ)) { perror("spawn"); exit(3); }
  posix_spawn_file_actions_destroy(&a); posix_spawnattr_destroy(&at);
  return pid;
}
static NSString *readThroughHelper(NSString *name, NSInteger expected) {
  int p[2]; pipe(p);
  char count[32]; snprintf(count, sizeof count, "%ld", (long)expected);
  char *args[] = {"repro", "read", (char *)name.UTF8String, count, NULL};
  pid_t pid = launch(args, -1, p[1]); close(p[1]);
  NSData *d = [[[NSFileHandle alloc] initWithFileDescriptor:p[0] closeOnDealloc:YES] readDataToEndOfFile];
  int st; waitpid(pid, &st, 0);
  return st == 0 ? [[NSString alloc] initWithData:d encoding:NSUTF8StringEncoding] : nil;
}

static void richCopy(NSPasteboard *b, long n) {
  [b clearContents];
  NSAttributedString *s = [[NSAttributedString alloc] initWithString:[NSString stringWithFormat:@"copy %ld", n]
      attributes:@{NSFontAttributeName : [NSFont boldSystemFontOfSize:14]}];
  [b writeObjects:@[ s ]];
}

int main(int argc, char **argv) { @autoreleasepool {
  if (argc == 4 && !strcmp(argv[1], "source")) return sourceMain(@(argv[2]), atoi(argv[3]));
  if (argc == 4 && !strcmp(argv[1], "read")) {
    NSString *t = readBoard([NSPasteboard pasteboardWithName:@(argv[2])], atol(argv[3]));
    if (!t) return 1;
    NSData *d = [t dataUsingEncoding:NSUTF8StringEncoding];
    return write(1, d.bytes, d.length) == (ssize_t)d.length ? 0 : 1;
  }
  if (argc != 5) { fputs("repro shared|own|helper <seconds> <source delay ms> <max tries>\n", stderr); return 64; }
  setvbuf(stdout, NULL, _IOLBF, 0);
  NSString *mode = @(argv[1]); double seconds = atof(argv[2]); long limit = atol(argv[4]);
  NSPasteboard *board = [NSPasteboard pasteboardWithUniqueName];
  NSString *name = board.name;
  int toSource[2], fromSource[2]; pipe(toSource); pipe(fromSource);
  char *args[] = {"repro", "source", (char *)name.UTF8String, argv[3], NULL};
  pid_t source = launch(args, toSource[0], fromSource[1]);
  lastBeat = now();
  [NSThread detachNewThreadWithBlock:^{
    for (;;) {
      usleep(200000);
      if (now() - lastBeat < 20) continue;
      printf("RESULT %s HUNG try %ld: main thread stuck for 20 s\n", argv[1], tries);
      char cmd[256]; snprintf(cmd, sizeof cmd, "/usr/bin/sample %d 1 -mayDie 2>/dev/null | sed -n '/Call graph/,/Total number/p' | head -90", getpid());
      system(cmd); kill(source, SIGKILL); fflush(stdout); _exit(2);
    }
  }];
  double end = now() + seconds; long got = 0, dropped = 0, wrong = 0, copies = 0; double slowest = 0;
  while (now() < end && tries < limit) { @autoreleasepool {
    tries++; lastBeat = now(); char c;
    write(toSource[1], "g", 1); if (read(fromSource[0], &c, 1) != 1) { puts("source died"); return 3; }
    NSInteger expected = board.changeCount;
    if (![board.types containsObject:kMarker]) { puts("no marker"); return 3; }
    __block NSString *answer = nil; dispatch_semaphore_t done = dispatch_semaphore_create(0);
    NSPasteboard *own = [mode isEqual:@"own"] ? ownBoard(name) : nil;
    [NSThread detachNewThreadWithBlock:^{ @autoreleasepool {
      if ([mode isEqual:@"helper"]) answer = readThroughHelper(name, expected);
      else answer = readBoard(own ?: [NSPasteboard pasteboardWithName:name], expected);
      dispatch_semaphore_signal(done);
    } }];
    for (int i = 0; i < 2; i++) {
      usleep(arc4random_uniform([mode isEqual:@"helper"] ? 40000 : 3000));
      double t = now(); richCopy(board, tries); copies++;
      slowest = MAX(slowest, now() - t);
    }
    while (dispatch_semaphore_wait(done, dispatch_time(DISPATCH_TIME_NOW, 1000000)))
      CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0, false);
    if (!answer) dropped++; else if ([answer isEqual:@"from the phone"]) got++; else wrong++;
  } }
  printf("RESULT %s ok: %ld pastes, %ld copies, %ld read, %ld dropped, %ld wrong, slowest copy %.1f ms\n",
         argv[1], tries, copies, got, dropped, wrong, slowest * 1000);
  kill(source, SIGKILL); [board releaseGlobally];
  return 0;
} }

// Watches the pointer for a YBar item when the bar runs with topmost=off
// behind macOS's MenuBarAgent (which clips NSTrackingArea hover events).
// Talks back to YBar via --trigger on enter/exit only; exits when YBar exits.
#import <AppKit/AppKit.h>
#import <CoreGraphics/CoreGraphics.h>
#import <dispatch/dispatch.h>
#import <libproc.h>
#import <signal.h>
#import <unistd.h>

static NSString *gYBarCLI = nil;
static NSString *gItemName = nil;
static NSString *gEnterEvent = nil;
static NSString *gExitEvent = nil;
static pid_t gYBarPID = 0;

static NSArray<NSValue *> *gItemRects = nil;
static NSTimeInterval gLastRectRefresh = 0;
static BOOL gRefreshingRects = NO;
static dispatch_queue_t gQueryQueue = nil;

static BOOL gPopupOpen = NO;
static BOOL gWaitForExit = NO;
static NSTimeInterval gOpenedAt = 0;
static NSTimeInterval gHoverStartedAt = 0;
static NSTimeInterval gLeftAt = 0;

static const NSTimeInterval kEnterDwellSec = 0.06;
static const NSTimeInterval kExitGraceSec = 0.16;
static const NSTimeInterval kPopupAppearGraceSec = 0.40;
static const NSTimeInterval kRectRefreshSec = 2.0;

static void tick(void);

static NSData *runCommand(NSString *launchPath, NSArray<NSString *> *args) {
  NSTask *task = [[NSTask alloc] init];
  task.executableURL = [NSURL fileURLWithPath:launchPath];
  task.arguments = args;
  NSPipe *pipe = [NSPipe pipe];
  task.standardOutput = pipe;
  task.standardError = [NSPipe pipe];
  NSError *err = nil;
  if (![task launchAndReturnError:&err]) {
    return nil;
  }
  NSData *data = [[pipe fileHandleForReading] readDataToEndOfFile];
  [task waitUntilExit];
  if (task.terminationStatus != 0) {
    return nil;
  }
  return data;
}

static void triggerEvent(NSString *eventName) {
  if (eventName.length == 0 || gYBarCLI.length == 0) {
    return;
  }
  dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INTERACTIVE, 0), ^{
    NSTask *task = [[NSTask alloc] init];
    task.executableURL = [NSURL fileURLWithPath:gYBarCLI];
    task.arguments = @[ @"--trigger", eventName ];
    task.standardOutput = [NSFileHandle fileHandleWithNullDevice];
    task.standardError = [NSFileHandle fileHandleWithNullDevice];
    [task launchAndReturnError:nil];
  });
}

static id queryJSON(NSString *target) {
  NSData *data = runCommand(gYBarCLI, @[ @"--query", target ]);
  if (data.length == 0) {
    return nil;
  }
  return [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
}

static BOOL screenRectForDisplayIndex(NSInteger arrIndex,
                                      NSDictionary<NSNumber *, NSNumber *> *displayIDs,
                                      NSArray<NSValue *> *fallbackFrames,
                                      CGFloat primaryH,
                                      CGRect *outRect) {
  NSNumber *didNum = displayIDs[@(arrIndex)];
  if (didNum != nil) {
    CGDirectDisplayID did = (CGDirectDisplayID)didNum.unsignedIntValue;
    CGRect bounds = CGDisplayBounds(did);
    if (bounds.size.width > 0 && bounds.size.height > 0) {
      *outRect = bounds;
      return YES;
    }
  }
  if (fallbackFrames.count == 0 || arrIndex < 1 || (NSUInteger)arrIndex > fallbackFrames.count) {
    return NO;
  }
  NSRect f = fallbackFrames[(NSUInteger)(arrIndex - 1)].rectValue;
  *outRect = CGRectMake(f.origin.x, primaryH - NSMaxY(f), f.size.width, f.size.height);
  return YES;
}

static void refreshItemRectsAsync(BOOL force) {
  NSTimeInterval now = [NSDate timeIntervalSinceReferenceDate];
  if (gRefreshingRects) {
    return;
  }
  if (!force && gItemRects.count > 0 && (now - gLastRectRefresh) < kRectRefreshSec) {
    return;
  }
  gRefreshingRects = YES;
  gLastRectRefresh = now;

  // Snapshot NSScreen frames on the main thread.
  NSArray<NSScreen *> *screens = [NSScreen screens];
  CGFloat primaryH = screens.count > 0 ? screens[0].frame.size.height : 0.0;
  NSMutableArray<NSValue *> *fallbackFrames = [NSMutableArray arrayWithCapacity:screens.count];
  for (NSScreen *s in screens) {
    [fallbackFrames addObject:[NSValue valueWithRect:s.frame]];
  }

  dispatch_async(gQueryQueue, ^{
    NSMutableDictionary<NSNumber *, NSNumber *> *displayIDs = [NSMutableDictionary dictionary];
    id displaysObj = queryJSON(@"displays");
    if ([displaysObj isKindOfClass:[NSArray class]]) {
      for (id entry in (NSArray *)displaysObj) {
        if (![entry isKindOfClass:[NSDictionary class]]) continue;
        NSDictionary *d = (NSDictionary *)entry;
        NSNumber *arr = d[@"arrangement-id"];
        NSNumber *did = d[@"DirectDisplayID"];
        if ([arr isKindOfClass:[NSNumber class]] && [did isKindOfClass:[NSNumber class]]) {
          displayIDs[arr] = did;
        }
      }
    }

    NSMutableArray<NSValue *> *fresh = [NSMutableArray array];
    id itemObj = queryJSON(gItemName);
    if ([itemObj isKindOfClass:[NSDictionary class]]) {
      NSDictionary *rectsDict = ((NSDictionary *)itemObj)[@"bounding_rects"];
      if ([rectsDict isKindOfClass:[NSDictionary class]]) {
        for (NSString *key in rectsDict) {
          if (![key hasPrefix:@"display-"]) continue;
          NSInteger arrIndex = [[key substringFromIndex:8] integerValue];
          NSDictionary *rectInfo = rectsDict[key];
          if (![rectInfo isKindOfClass:[NSDictionary class]]) continue;
          NSArray *origin = rectInfo[@"origin"];
          NSArray *size = rectInfo[@"size"];
          if (![origin isKindOfClass:[NSArray class]] || origin.count < 2) continue;
          if (![size isKindOfClass:[NSArray class]] || size.count < 2) continue;

          CGRect screenRect = CGRectZero;
          if (!screenRectForDisplayIndex(arrIndex, displayIDs, fallbackFrames, primaryH, &screenRect)) {
            continue;
          }

          CGFloat ox = [origin[0] doubleValue];
          CGFloat oy = [origin[1] doubleValue];
          CGFloat w = [size[0] doubleValue];
          CGFloat h = [size[1] doubleValue];
          if (w <= 0 || h <= 0) continue;

          CGRect globalRect = CGRectMake(screenRect.origin.x + ox, screenRect.origin.y + oy, w, h);
          [fresh addObject:[NSValue valueWithRect:NSRectFromCGRect(globalRect)]];
        }
      }
    }

    dispatch_async(dispatch_get_main_queue(), ^{
      gRefreshingRects = NO;
      if (fresh.count > 0) {
        gItemRects = [fresh copy];
      }
    });
  });
}

static BOOL pointNearAnyTopBand(CGPoint pt) {
  NSArray<NSScreen *> *screens = [NSScreen screens];
  if (screens.count == 0) {
    return NO;
  }
  CGFloat primaryH = screens[0].frame.size.height;
  for (NSScreen *s in screens) {
    NSRect f = s.frame;
    CGFloat topY = primaryH - NSMaxY(f);
    if (pt.x >= f.origin.x && pt.x <= NSMaxX(f) && pt.y >= topY && pt.y <= topY + 60.0) {
      return YES;
    }
  }
  return NO;
}

static BOOL matchingItemRect(CGPoint pt, CGFloat padX, CGFloat padBottom, CGRect *outRect) {
  for (NSValue *val in gItemRects) {
    CGRect r = NSRectToCGRect(val.rectValue);
    CGRect expanded = CGRectMake(r.origin.x - padX, r.origin.y,
                                 r.size.width + padX * 2.0, r.size.height + padBottom);
    if (CGRectContainsPoint(expanded, pt)) {
      if (outRect) *outRect = r;
      return YES;
    }
  }
  return NO;
}

typedef struct {
  BOOL barVisibleAtPoint;
  BOOL occludedAtPoint;
  BOOL hasPopup;
  CGRect popupRect;
} WindowScan;

static WindowScan scanWindows(CGPoint pt) {
  WindowScan scan = { NO, NO, NO, CGRectZero };
  CFArrayRef list = CGWindowListCopyWindowInfo(kCGWindowListOptionOnScreenOnly, kCGNullWindowID);
  if (!list) {
    return scan;
  }
  NSArray *windows = CFBridgingRelease(list);
  for (NSDictionary *w in windows) {
    double alpha = [w[(id)kCGWindowAlpha] doubleValue];
    if (alpha <= 0.01) continue;

    NSDictionary *bdict = w[(id)kCGWindowBounds];
    if (![bdict isKindOfClass:[NSDictionary class]]) continue;
    CGRect bounds = CGRectZero;
    if (!CGRectMakeWithDictionaryRepresentation((__bridge CFDictionaryRef)bdict, &bounds)) continue;
    if (bounds.size.width <= 0 || bounds.size.height <= 0) continue;

    pid_t ownerPID = (pid_t)[w[(id)kCGWindowOwnerPID] intValue];
    NSInteger layer = [w[(id)kCGWindowLayer] integerValue];
    NSString *ownerName = w[(id)kCGWindowOwnerName];

    if (ownerPID == gYBarPID) {
      if (layer >= 50) {
        if (!scan.hasPopup) {
          scan.hasPopup = YES;
          scan.popupRect = bounds;
        } else {
          scan.popupRect = CGRectUnion(scan.popupRect, bounds);
        }
      } else if (bounds.size.height <= 64.0 && CGRectContainsPoint(bounds, pt)) {
        scan.barVisibleAtPoint = YES;
      }
      continue;
    }

    if (!CGRectContainsPoint(bounds, pt)) {
      continue;
    }

    // Native menu bar dropped down (layer 24) or another app's menu/popup (>= 100).
    if (layer == 24 || layer >= 100) {
      scan.occludedAtPoint = YES;
      continue;
    }

    // A normal app window covering the bar (e.g. AeroSpace fullscreen --no-outer-gaps).
    // Ignore JankyBorders' hollow overlay.
    if (layer == 0 && ![ownerName isEqualToString:@"borders"]) {
      scan.occludedAtPoint = YES;
    }
  }
  return scan;
}

static void scheduleFollowUp(NSTimeInterval delay) {
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delay * NSEC_PER_SEC)),
                 dispatch_get_main_queue(), ^{
                   tick();
                 });
}

static void tick(void) {
  if (gYBarPID > 0 && kill(gYBarPID, 0) != 0) {
    exit(0);
  }

  CGEventRef ev = CGEventCreate(NULL);
  if (!ev) {
    return;
  }
  CGPoint pt = CGEventGetLocation(ev);
  CFRelease(ev);

  NSTimeInterval now = [NSDate timeIntervalSinceReferenceDate];

  // Fast path: pointer is away from any bar and popup is closed.
  if (!gPopupOpen && !gWaitForExit && !pointNearAnyTopBand(pt)) {
    gHoverStartedAt = 0;
    return;
  }

  if (pointNearAnyTopBand(pt) || gItemRects.count == 0) {
    refreshItemRectsAsync(NO);
  }

  CGRect itemRect = CGRectZero;
  BOOL onIcon = matchingItemRect(pt, 0.0, 0.0, &itemRect);

  if (gWaitForExit) {
    if (!onIcon) {
      gWaitForExit = NO;
    }
    return;
  }

  if (!gPopupOpen) {
    // Do not trigger when jammed against the top 1pt edge (native menu bar reveal).
    if (!onIcon || pt.y < itemRect.origin.y + 2.0) {
      gHoverStartedAt = 0;
      return;
    }
    WindowScan scan = scanWindows(pt);
    if (!scan.barVisibleAtPoint || scan.occludedAtPoint) {
      gHoverStartedAt = 0;
      return;
    }
    if (gHoverStartedAt == 0) {
      gHoverStartedAt = now;
      scheduleFollowUp(kEnterDwellSec + 0.01);
      return;
    }
    if ((now - gHoverStartedAt) >= kEnterDwellSec) {
      gPopupOpen = YES;
      gOpenedAt = now;
      gLeftAt = 0;
      gHoverStartedAt = 0;
      triggerEvent(gEnterEvent);
    }
    return;
  }

  // Popup is open: stay open while on the icon (with a small bridge down into
  // the popup) or anywhere inside the popup window.
  WindowScan scan = scanWindows(pt);
  if (!scan.hasPopup && (now - gOpenedAt) >= kPopupAppearGraceSec) {
    // Popup closed externally (e.g. user clicked Open CodexBar or toggled it off).
    gPopupOpen = NO;
    gLeftAt = 0;
    gHoverStartedAt = 0;
    if (onIcon) {
      gWaitForExit = YES;
    }
    return;
  }

  BOOL onIconBridge = matchingItemRect(pt, 4.0, 8.0, NULL);
  BOOL onPopup = scan.hasPopup && CGRectContainsPoint(CGRectInset(scan.popupRect, -6.0, -6.0), pt);
  if (onIconBridge || onPopup) {
    gLeftAt = 0;
    return;
  }

  if (gLeftAt == 0) {
    gLeftAt = now;
    scheduleFollowUp(kExitGraceSec + 0.01);
    return;
  }
  if ((now - gLeftAt) >= kExitGraceSec) {
    gPopupOpen = NO;
    gLeftAt = 0;
    gHoverStartedAt = 0;
    triggerEvent(gExitEvent);
  }
}

static pid_t findYBarPID(pid_t explicitPID) {
  if (explicitPID > 1 && kill(explicitPID, 0) == 0) {
    char path[PROC_PIDPATHINFO_MAXSIZE] = {0};
    if (proc_pidpath(explicitPID, path, sizeof(path)) > 0) {
      NSString *exe = [NSString stringWithUTF8String:path];
      if ([[exe lastPathComponent] isEqualToString:@"ybar"]) {
        return explicitPID;
      }
    }
  }
  NSArray<NSRunningApplication *> *apps =
      [NSRunningApplication runningApplicationsWithBundleIdentifier:@"com.ybar.YBar"];
  if (apps.count > 0) {
    return apps[0].processIdentifier;
  }
  return 0;
}

static void claimPIDFile(NSString *pidPath) {
  if (pidPath.length == 0) return;

  NSString *dir = [pidPath stringByDeletingLastPathComponent];
  [[NSFileManager defaultManager] createDirectoryAtPath:dir
                            withIntermediateDirectories:YES
                                             attributes:nil
                                                  error:nil];

  NSString *existing = [NSString stringWithContentsOfFile:pidPath
                                                 encoding:NSUTF8StringEncoding
                                                    error:nil];
  pid_t oldPID = (pid_t)[existing intValue];
  pid_t selfPID = getpid();
  if (oldPID > 1 && oldPID != selfPID && kill(oldPID, 0) == 0) {
    char oldPath[PROC_PIDPATHINFO_MAXSIZE] = {0};
    char selfPath[PROC_PIDPATHINFO_MAXSIZE] = {0};
    if (proc_pidpath(oldPID, oldPath, sizeof(oldPath)) > 0 &&
        proc_pidpath(selfPID, selfPath, sizeof(selfPath)) > 0 &&
        strcmp(oldPath, selfPath) == 0) {
      kill(oldPID, SIGTERM);
      usleep(50000);
    }
  }

  NSString *pidStr = [NSString stringWithFormat:@"%d\n", (int)selfPID];
  [pidStr writeToFile:pidPath atomically:YES encoding:NSUTF8StringEncoding error:nil];
}

int main(int argc, const char *argv[]) {
  @autoreleasepool {
    if (argc < 6) {
      fprintf(stderr,
              "usage: hover_watch <ybar-cli> <item> <enter-event> <exit-event> <pidfile> [ybar-pid]\n");
      return 1;
    }

    gYBarCLI = [NSString stringWithUTF8String:argv[1]];
    gItemName = [NSString stringWithUTF8String:argv[2]];
    gEnterEvent = [NSString stringWithUTF8String:argv[3]];
    gExitEvent = [NSString stringWithUTF8String:argv[4]];
    NSString *pidFile = [NSString stringWithUTF8String:argv[5]];
    pid_t argPID = (argc >= 7) ? (pid_t)atoi(argv[6]) : 0;

    claimPIDFile(pidFile);

    NSApplication *app = [NSApplication sharedApplication];
    [app setActivationPolicy:NSApplicationActivationPolicyProhibited];

    gYBarPID = findYBarPID(argPID);
    if (gYBarPID <= 0) {
      return 1;
    }

    gQueryQueue = dispatch_queue_create("com.ybar.hover_watch.query", DISPATCH_QUEUE_SERIAL);
    gItemRects = @[];
    refreshItemRectsAsync(YES);
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.6 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
                     if (gItemRects.count == 0) {
                       refreshItemRectsAsync(YES);
                     }
                   });

    // Exit immediately when the YBar process exits.
    dispatch_source_t procSrc = dispatch_source_create(
        DISPATCH_SOURCE_TYPE_PROC, (uintptr_t)gYBarPID, DISPATCH_PROC_EXIT, dispatch_get_main_queue());
    dispatch_source_set_event_handler(procSrc, ^{
      exit(0);
    });
    dispatch_resume(procSrc);

    // Refresh bounding rects whenever displays change.
    [[NSNotificationCenter defaultCenter]
        addObserverForName:NSApplicationDidChangeScreenParametersNotification
                    object:nil
                     queue:[NSOperationQueue mainQueue]
                usingBlock:^(__unused NSNotification *note) {
                  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.5 * NSEC_PER_SEC)),
                                 dispatch_get_main_queue(), ^{
                                   refreshItemRectsAsync(YES);
                                 });
                }];

    // React immediately to pointer movement without needing Accessibility.
    id monitor = [NSEvent addGlobalMonitorForEventsMatchingMask:NSEventMaskMouseMoved
                                                        handler:^(__unused NSEvent *event) {
                                                          tick();
                                                        }];
    (void)monitor;

    // Slow fallback timer handles cases where global monitor events are paused
    // (e.g. over MenuBarAgent or secure input) and monitors YBar liveness.
    NSTimer *timer = [NSTimer scheduledTimerWithTimeInterval:0.15
                                                     repeats:YES
                                                       block:^(__unused NSTimer *t) {
                                                         tick();
                                                       }];
    timer.tolerance = 0.05;

    [app run];
  }
  return 0;
}

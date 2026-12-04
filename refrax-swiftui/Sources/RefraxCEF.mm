// CEF engine for the SwiftUI app. No main(): SwiftUI owns the run loop, and
// CEF is pumped from a timer (external_message_pump).

#import "RefraxCEF.h"

#include "include/cef_app.h"
#include "include/cef_application_mac.h"
#include "include/cef_browser.h"
#include "include/cef_client.h"
#include "include/wrapper/cef_helpers.h"
#include "include/wrapper/cef_library_loader.h"

static BOOL g_context_ready = NO;
static NSTimer* g_pump_timer = nil;
// Views requested before CEF was ready, with the URL to load in each.
static NSMutableArray<NSDictionary*>* g_pending = nil;

@interface RefraxApplication : NSApplication <CefAppProtocol> {
 @private
  BOOL handlingSendEvent_;
}
@end

@implementation RefraxApplication
- (BOOL)isHandlingSendEvent {
  return handlingSendEvent_;
}
- (void)setHandlingSendEvent:(BOOL)handlingSendEvent {
  handlingSendEvent_ = handlingSendEvent;
}
- (void)sendEvent:(NSEvent*)event {
  CefScopedSendingEvent sendingEventScoper;
  [super sendEvent:event];
}
@end

class RefraxClient : public CefClient, public CefLifeSpanHandler {
 public:
  CefRefPtr<CefLifeSpanHandler> GetLifeSpanHandler() override { return this; }

  void OnAfterCreated(CefRefPtr<CefBrowser> browser) override {
    CEF_REQUIRE_UI_THREAD();
    NSView* view = CAST_CEF_WINDOW_HANDLE_TO_NSVIEW(
        browser->GetHost()->GetWindowHandle());
    view.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
  }

  IMPLEMENT_REFCOUNTING(RefraxClient);
};

static void CreateBrowserNow(NSView* view, NSString* url) {
  NSRect bounds = view.bounds;
  CefWindowInfo window_info;
  window_info.SetAsChild(
      CAST_NSVIEW_TO_CEF_WINDOW_HANDLE(view),
      CefRect(0, 0, (int)bounds.size.width, (int)bounds.size.height));
  CefBrowserSettings browser_settings;
  CefRefPtr<RefraxClient> client(new RefraxClient);
  CefBrowserHost::CreateBrowser(window_info, client, url.UTF8String,
                                browser_settings, nullptr, nullptr);
}

class RefraxApp : public CefApp, public CefBrowserProcessHandler {
 public:
  CefRefPtr<CefBrowserProcessHandler> GetBrowserProcessHandler() override {
    return this;
  }

  void OnContextInitialized() override {
    CEF_REQUIRE_UI_THREAD();
    g_context_ready = YES;
    for (NSDictionary* item in g_pending) {
      CreateBrowserNow(item[@"view"], item[@"url"]);
    }
    [g_pending removeAllObjects];
  }

  IMPLEMENT_REFCOUNTING(RefraxApp);
};

static CefRefPtr<RefraxApp> g_app;

@implementation RefraxCEF

+ (void)startEngine {
  g_pending = [NSMutableArray array];

  // The CEF wrapper calls into the framework through pointers that this
  // loader fills in. It must run before any other CEF call, and the loader
  // must outlive CEF, so it is never freed.
  static CefScopedLibraryLoader* loader = new CefScopedLibraryLoader();
  if (!loader->LoadInMain()) {
    NSLog(@"Could not load the CEF framework");
    return;
  }

  CefSettings settings;
  settings.no_sandbox = true;
  settings.external_message_pump = true;
  settings.multi_threaded_message_loop = false;

  static char* argv0[] = {(char*)"Refrax", nullptr};
  CefMainArgs main_args(1, argv0);

  g_app = new RefraxApp;
  if (!CefInitialize(main_args, settings, g_app.get(), nullptr)) {
    NSLog(@"CefInitialize failed");
    return;
  }

  // Pump CEF about 60 times a second from the SwiftUI run loop.
  g_pump_timer = [NSTimer scheduledTimerWithTimeInterval:1.0 / 60.0
                                                 repeats:YES
                                                   block:^(NSTimer* t) {
                                                     CefDoMessageLoopWork();
                                                   }];
}

+ (void)stopEngine {
  [g_pump_timer invalidate];
  g_pump_timer = nil;
  CefShutdown();
}

+ (NSView*)createBrowserViewWithURL:(NSString*)url {
  NSView* view = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, 800, 600)];
  if (g_context_ready) {
    CreateBrowserNow(view, url);
  } else {
    [g_pending addObject:@{@"view" : view, @"url" : url}];
  }
  return view;
}

@end

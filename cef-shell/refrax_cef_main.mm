// Refrax CEF bridge (milestone 1): one CEF browser as a child of an NSView
// inside a normal macOS window. Replaces tests/cefsimple/cefsimple_mac.mm in
// the CEF 150 sample so CI can build it. No tab UI yet.

#import <Cocoa/Cocoa.h>

#include "include/cef_application_mac.h"
#include "include/cef_app.h"
#include "include/cef_browser.h"
#include "include/cef_client.h"
#include "include/wrapper/cef_helpers.h"
#include "include/wrapper/cef_library_loader.h"

static NSView* g_content_view = nil;

// Minimal client: quits the message loop when the browser closes.
class RefraxClient : public CefClient, public CefLifeSpanHandler {
 public:
  CefRefPtr<CefLifeSpanHandler> GetLifeSpanHandler() override { return this; }

  void OnBeforeClose(CefRefPtr<CefBrowser> browser) override {
    CefQuitMessageLoop();
  }

  IMPLEMENT_REFCOUNTING(RefraxClient);
};

// Browser-process app: creates the first browser once CEF is ready.
class RefraxApp : public CefApp, public CefBrowserProcessHandler {
 public:
  CefRefPtr<CefBrowserProcessHandler> GetBrowserProcessHandler() override {
    return this;
  }

  void OnContextInitialized() override {
    CEF_REQUIRE_UI_THREAD();

    NSRect bounds = [g_content_view bounds];
    CefWindowInfo window_info;
    window_info.SetAsChild(
        CAST_NSVIEW_TO_CEF_WINDOW_HANDLE(g_content_view),
        CefRect(0, 0, (int)bounds.size.width, (int)bounds.size.height));

    CefBrowserSettings browser_settings;
    CefRefPtr<RefraxClient> client(new RefraxClient);
    CefBrowserHost::CreateBrowser(window_info, client,
                                  "https://www.google.com", browser_settings,
                                  nullptr, nullptr);
  }

  IMPLEMENT_REFCOUNTING(RefraxApp);
};

// NSApplication subclass that CEF requires on macOS.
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

- (void)terminate:(id)sender {
  CefQuitMessageLoop();
}
@end

// Quits the app when the main window closes.
@interface RefraxWindowDelegate : NSObject <NSWindowDelegate>
@end

@implementation RefraxWindowDelegate
- (void)windowWillClose:(NSNotification*)notification {
  CefQuitMessageLoop();
}
@end

int main(int argc, char* argv[]) {
  CefScopedLibraryLoader library_loader;
  if (!library_loader.LoadInMain()) {
    return 1;
  }

  CefMainArgs main_args(argc, argv);

  @autoreleasepool {
    [RefraxApplication sharedApplication];
    CHECK([NSApp isKindOfClass:[RefraxApplication class]]);

    NSUInteger style = NSWindowStyleMaskTitled | NSWindowStyleMaskClosable |
                       NSWindowStyleMaskResizable |
                       NSWindowStyleMaskMiniaturizable;
    NSWindow* window = [[NSWindow alloc]
        initWithContentRect:NSMakeRect(200, 200, 1100, 760)
                  styleMask:style
                    backing:NSBackingStoreBuffered
                      defer:NO];
    [window setTitle:@"Refrax"];
    RefraxWindowDelegate* window_delegate =
        [[RefraxWindowDelegate alloc] init];
    [window setDelegate:window_delegate];
    g_content_view = window.contentView;
    [window makeKeyAndOrderFront:nil];

    CefSettings settings;
    settings.no_sandbox = true;

    CefRefPtr<RefraxApp> app(new RefraxApp);
    if (!CefInitialize(main_args, settings, app.get(), nullptr)) {
      return CefGetExitCode();
    }

    [NSApp activateIgnoringOtherApps:YES];
    CefRunMessageLoop();
    CefShutdown();
  }

  return 0;
}

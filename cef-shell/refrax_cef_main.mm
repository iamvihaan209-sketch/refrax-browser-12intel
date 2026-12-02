// Refrax CEF bridge: tabs. Each tab is its own CEF browser living in a view
// inside one macOS window. A tab strip sits on top. Cmd+T opens a tab,
// Cmd+W closes the current one. Replaces tests/cefsimple/cefsimple_mac.mm in
// the CEF 150 sample so CI can build it.

#import <Cocoa/Cocoa.h>

#include <map>

#include "include/cef_application_mac.h"
#include "include/cef_app.h"
#include "include/cef_browser.h"
#include "include/cef_client.h"
#include "include/wrapper/cef_helpers.h"
#include "include/wrapper/cef_library_loader.h"

static const CGFloat kBarHeight = 36;
static const CGFloat kTabWidth = 150;
static const char* kNewTabURL = "https://www.google.com";

static NSView* g_bar = nil;      // tab strip
static NSView* g_content = nil;  // area holding one visible browser view
static NSMutableArray<NSNumber*>* g_order = nil;
static NSMutableDictionary<NSNumber*, NSView*>* g_views = nil;
static NSMutableDictionary<NSNumber*, NSButton*>* g_buttons = nil;
static std::map<int, CefRefPtr<CefBrowser>> g_browsers;
static int g_next_id = 1;
static int g_active_id = 0;

static void ActivateTab(int id);
static void RemoveTab(int id);
static void LayoutTabBar();
static void OpenTab(const char* url);

// Tab bar actions.
@interface RefraxTabBar : NSObject
+ (instancetype)shared;
- (void)newTab:(id)sender;
- (void)closeTab:(id)sender;
- (void)selectTab:(id)sender;
@end

@implementation RefraxTabBar
+ (instancetype)shared {
  static RefraxTabBar* instance = nil;
  static dispatch_once_t once;
  dispatch_once(&once, ^{
    instance = [[RefraxTabBar alloc] init];
  });
  return instance;
}

- (void)newTab:(id)sender {
  OpenTab(kNewTabURL);
}

- (void)closeTab:(id)sender {
  auto it = g_browsers.find(g_active_id);
  if (it != g_browsers.end()) {
    it->second->GetHost()->CloseBrowser(false);
  }
}

- (void)selectTab:(id)sender {
  ActivateTab((int)[sender tag]);
}
@end

// One client per tab. Keeps the tab's id so callbacks reach the right tab.
class RefraxClient : public CefClient,
                     public CefLifeSpanHandler,
                     public CefDisplayHandler {
 public:
  explicit RefraxClient(int id) : id_(id) {}

  CefRefPtr<CefLifeSpanHandler> GetLifeSpanHandler() override { return this; }
  CefRefPtr<CefDisplayHandler> GetDisplayHandler() override { return this; }

  void OnAfterCreated(CefRefPtr<CefBrowser> browser) override {
    CEF_REQUIRE_UI_THREAD();
    g_browsers[id_] = browser;
    NSView* view = CAST_CEF_WINDOW_HANDLE_TO_NSVIEW(
        browser->GetHost()->GetWindowHandle());
    view.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    if (id_ != g_active_id) {
      browser->GetHost()->WasHidden(true);
    }
  }

  void OnTitleChange(CefRefPtr<CefBrowser> browser,
                     const CefString& title) override {
    CEF_REQUIRE_UI_THREAD();
    NSButton* button = g_buttons[@(id_)];
    if (button) {
      std::string utf8(title);
      button.title = [NSString stringWithUTF8String:utf8.c_str()];
    }
  }

  void OnBeforeClose(CefRefPtr<CefBrowser> browser) override {
    CEF_REQUIRE_UI_THREAD();
    RemoveTab(id_);
  }

 private:
  const int id_;
  IMPLEMENT_REFCOUNTING(RefraxClient);
};

// Browser-process app: opens the first tab once CEF is ready.
class RefraxApp : public CefApp, public CefBrowserProcessHandler {
 public:
  CefRefPtr<CefBrowserProcessHandler> GetBrowserProcessHandler() override {
    return this;
  }

  void OnContextInitialized() override {
    CEF_REQUIRE_UI_THREAD();
    OpenTab(kNewTabURL);
  }

  IMPLEMENT_REFCOUNTING(RefraxApp);
};

static void LayoutTabBar() {
  CGFloat x = 8;
  for (NSNumber* key in g_order) {
    NSButton* button = g_buttons[key];
    button.frame = NSMakeRect(x, (kBarHeight - 24) / 2, kTabWidth, 24);
    x += kTabWidth + 6;
  }
}

static void OpenTab(const char* url) {
  int id = g_next_id++;
  NSNumber* key = @(id);

  NSView* view = [[NSView alloc] initWithFrame:g_content.bounds];
  view.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
  view.hidden = YES;
  [g_content addSubview:view];

  NSButton* button = [NSButton buttonWithTitle:@"New Tab"
                                        target:[RefraxTabBar shared]
                                        action:@selector(selectTab:)];
  button.tag = id;
  button.bezelStyle = NSBezelStyleRecessed;
  [g_bar addSubview:button];

  [g_order addObject:key];
  g_views[key] = view;
  g_buttons[key] = button;
  LayoutTabBar();

  NSRect bounds = view.bounds;
  CefWindowInfo window_info;
  window_info.SetAsChild(
      CAST_NSVIEW_TO_CEF_WINDOW_HANDLE(view),
      CefRect(0, 0, (int)bounds.size.width, (int)bounds.size.height));
  CefBrowserSettings browser_settings;
  CefRefPtr<RefraxClient> client(new RefraxClient(id));
  CefBrowserHost::CreateBrowser(window_info, client, url, browser_settings,
                                nullptr, nullptr);

  ActivateTab(id);
}

static void ActivateTab(int id) {
  g_active_id = id;
  for (NSNumber* key in g_order) {
    int k = key.intValue;
    BOOL active = (k == id);
    g_views[key].hidden = !active;
    g_buttons[key].state =
        active ? NSControlStateValueOn : NSControlStateValueOff;
    auto it = g_browsers.find(k);
    if (it != g_browsers.end()) {
      it->second->GetHost()->WasHidden(!active);
      if (active) {
        it->second->GetHost()->SetFocus(true);
      }
    }
  }
}

static void RemoveTab(int id) {
  NSNumber* key = @(id);
  NSView* view = g_views[key];
  NSButton* button = g_buttons[key];
  [g_views removeObjectForKey:key];
  [g_buttons removeObjectForKey:key];
  [g_order removeObject:key];
  g_browsers.erase(id);

  // Defer removal so CEF finishes tearing down the browser view first.
  dispatch_async(dispatch_get_main_queue(), ^{
    [view removeFromSuperview];
    [button removeFromSuperview];
  });
  LayoutTabBar();

  if (g_order.count == 0) {
    CefQuitMessageLoop();
    return;
  }
  if (g_active_id == id) {
    ActivateTab(g_order.lastObject.intValue);
  }
}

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

static void BuildMenu() {
  NSMenu* mainMenu = [[NSMenu alloc] init];

  NSMenuItem* appItem = [[NSMenuItem alloc] init];
  [mainMenu addItem:appItem];
  NSMenu* appMenu = [[NSMenu alloc] init];
  [appMenu addItemWithTitle:@"Quit Refrax"
                     action:@selector(terminate:)
              keyEquivalent:@"q"];
  [appItem setSubmenu:appMenu];

  NSMenuItem* tabItem = [[NSMenuItem alloc] init];
  [mainMenu addItem:tabItem];
  NSMenu* tabMenu = [[NSMenu alloc] initWithTitle:@"Tabs"];
  NSMenuItem* newItem = [tabMenu addItemWithTitle:@"New Tab"
                                           action:@selector(newTab:)
                                    keyEquivalent:@"t"];
  newItem.target = [RefraxTabBar shared];
  NSMenuItem* closeItem = [tabMenu addItemWithTitle:@"Close Tab"
                                             action:@selector(closeTab:)
                                      keyEquivalent:@"w"];
  closeItem.target = [RefraxTabBar shared];
  [tabItem setSubmenu:tabMenu];

  [NSApp setMainMenu:mainMenu];
}

int main(int argc, char* argv[]) {
  CefScopedLibraryLoader library_loader;
  if (!library_loader.LoadInMain()) {
    return 1;
  }

  CefMainArgs main_args(argc, argv);

  @autoreleasepool {
    [RefraxApplication sharedApplication];
    CHECK([NSApp isKindOfClass:[RefraxApplication class]]);

    g_order = [NSMutableArray array];
    g_views = [NSMutableDictionary dictionary];
    g_buttons = [NSMutableDictionary dictionary];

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

    NSView* root = window.contentView;
    NSRect rb = root.bounds;
    g_bar = [[NSView alloc]
        initWithFrame:NSMakeRect(0, rb.size.height - kBarHeight, rb.size.width,
                                 kBarHeight)];
    g_bar.autoresizingMask = NSViewWidthSizable | NSViewMinYMargin;
    g_content = [[NSView alloc]
        initWithFrame:NSMakeRect(0, 0, rb.size.width,
                                 rb.size.height - kBarHeight)];
    g_content.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    [root addSubview:g_bar];
    [root addSubview:g_content];

    BuildMenu();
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

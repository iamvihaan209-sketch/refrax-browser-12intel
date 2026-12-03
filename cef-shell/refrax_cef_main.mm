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

static const CGFloat kNavHeight = 72;  // nav row + address bar, top of sidebar
static const char* kNewTabURL = "https://www.google.com";

static NSView* g_bar = nil;      // vertical tab sidebar
static NSButton* g_new_button = nil;
static NSButton* g_downloads = nil;
static NSButton* g_spaces = nil;
static NSView* g_root = nil;
static BOOL g_sidebar_visible = YES;
static const CGFloat kSidebarWidth = 220;
static NSView* g_nav = nil;      // back/forward/reload + address bar
static NSTextField* g_address = nil;
static NSMutableDictionary<NSNumber*, NSString*>* g_urls = nil;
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
static void LayoutChrome();
static CefRefPtr<CefBrowser> ActiveBrowser();
static void OpenTab(const char* url);

// Tab bar actions.
@interface RefraxTabBar : NSObject
+ (instancetype)shared;
- (void)newTab:(id)sender;
- (void)closeTab:(id)sender;
- (void)selectTab:(id)sender;
- (void)goBack:(id)sender;
- (void)goForward:(id)sender;
- (void)reload:(id)sender;
- (void)submitAddress:(id)sender;
- (void)focusAddress:(id)sender;
- (void)toggleSidebar:(id)sender;
- (void)showDownloads:(id)sender;
- (void)showSpaces:(id)sender;
- (void)popUpNote:(NSString*)text from:(NSView*)anchor;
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

- (void)goBack:(id)sender {
  CefRefPtr<CefBrowser> b = ActiveBrowser();
  if (b) b->GoBack();
}

- (void)goForward:(id)sender {
  CefRefPtr<CefBrowser> b = ActiveBrowser();
  if (b) b->GoForward();
}

- (void)reload:(id)sender {
  CefRefPtr<CefBrowser> b = ActiveBrowser();
  if (b) b->Reload();
}

// Turns typed text into a URL: a bare host gets https://, anything with
// spaces or no dot becomes a Google search.
- (void)submitAddress:(id)sender {
  NSString* text = [[g_address stringValue]
      stringByTrimmingCharactersInSet:[NSCharacterSet
                                          whitespaceAndNewlineCharacterSet]];
  if (text.length == 0) return;

  NSString* target = nil;
  if ([text hasPrefix:@"http://"] || [text hasPrefix:@"https://"] ||
      [text hasPrefix:@"file://"]) {
    target = text;
  } else if ([text rangeOfString:@" "].location == NSNotFound &&
             [text rangeOfString:@"."].location != NSNotFound) {
    target = [@"https://" stringByAppendingString:text];
  } else {
    NSString* query = [text stringByAddingPercentEncodingWithAllowedCharacters:
                               [NSCharacterSet URLQueryAllowedCharacterSet]];
    target = [@"https://www.google.com/search?q=" stringByAppendingString:query];
  }

  CefRefPtr<CefBrowser> b = ActiveBrowser();
  if (b) {
    CefRefPtr<CefFrame> frame = b->GetMainFrame();
    frame->LoadURL(target.UTF8String);
  }
}

- (void)focusAddress:(id)sender {
  [g_address.window makeFirstResponder:g_address];
  [g_address selectText:nil];
}

- (void)toggleSidebar:(id)sender {
  g_sidebar_visible = !g_sidebar_visible;
  LayoutChrome();
}

- (void)showDownloads:(id)sender {
  [self popUpNote:@"No downloads yet" from:sender];
}

- (void)showSpaces:(id)sender {
  [self popUpNote:@"Spaces are coming soon" from:sender];
}

- (void)popUpNote:(NSString*)text from:(NSView*)anchor {
  NSMenu* menu = [[NSMenu alloc] init];
  [menu addItemWithTitle:text action:nil keyEquivalent:@""];
  [menu popUpMenuPositioningItem:nil
                      atLocation:NSMakePoint(0, anchor.bounds.size.height + 4)
                          inView:anchor];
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

  void OnAddressChange(CefRefPtr<CefBrowser> browser,
                       CefRefPtr<CefFrame> frame,
                       const CefString& url) override {
    CEF_REQUIRE_UI_THREAD();
    if (!frame->IsMain()) return;
    std::string utf8(url);
    NSString* value = [NSString stringWithUTF8String:utf8.c_str()];
    g_urls[@(id_)] = value;
    if (id_ == g_active_id) {
      g_address.stringValue = value;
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

static CefRefPtr<CefBrowser> ActiveBrowser() {
  auto it = g_browsers.find(g_active_id);
  if (it == g_browsers.end()) return CefRefPtr<CefBrowser>();
  return it->second;
}

static void LayoutTabBar() {
  CGFloat top = g_bar.bounds.size.height;
  CGFloat width = g_bar.bounds.size.width;
  // Tabs sit below the nav row and address bar.
  g_new_button.frame = NSMakeRect(8, top - kNavHeight - 38, width - 16, 30);
  CGFloat y = top - kNavHeight - 78;
  for (NSNumber* key in g_order) {
    NSButton* button = g_buttons[key];
    button.frame = NSMakeRect(8, y, width - 16, 30);
    y -= 36;
  }
  // Arc-style footer: Downloads bottom-left, Spaces bottom-right.
  g_downloads.frame = NSMakeRect(8, 8, 110, 28);
  g_spaces.frame = NSMakeRect(width - 118, 8, 110, 28);
}

// Sidebar on the left (nav row at its top, footer at its bottom), content
// on the right. With the sidebar hidden, the nav row spans the window top.
static void LayoutChrome() {
  NSRect b = g_root.bounds;
  CGFloat sw = g_sidebar_visible ? kSidebarWidth : 0;
  g_bar.hidden = !g_sidebar_visible;
  g_bar.frame = NSMakeRect(0, 0, sw, b.size.height);
  g_nav.frame = NSMakeRect(0, b.size.height - kNavHeight,
                           g_sidebar_visible ? sw : b.size.width, kNavHeight);
  if (g_sidebar_visible) {
    g_content.frame = NSMakeRect(sw, 0, b.size.width - sw, b.size.height);
  } else {
    g_content.frame = NSMakeRect(0, 0, b.size.width,
                                 b.size.height - kNavHeight);
  }
  LayoutTabBar();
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
  g_urls[key] = @"";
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
  g_address.stringValue = g_urls[@(id)] ?: @"";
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
  [g_urls removeObjectForKey:key];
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

- (void)windowDidResize:(NSNotification*)notification {
  LayoutChrome();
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
  NSMenuItem* addressItem = [tabMenu addItemWithTitle:@"Focus Address Bar"
                                               action:@selector(focusAddress:)
                                        keyEquivalent:@"l"];
  addressItem.target = [RefraxTabBar shared];
  NSMenuItem* sidebarItem = [tabMenu addItemWithTitle:@"Toggle Sidebar"
                                               action:@selector(toggleSidebar:)
                                        keyEquivalent:@"b"];
  sidebarItem.target = [RefraxTabBar shared];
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
    g_urls = [NSMutableDictionary dictionary];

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
    g_root = root;
    RefraxTabBar* actions = [RefraxTabBar shared];

    // Sidebar: the whole left column.
    g_bar = [[NSView alloc] initWithFrame:NSZeroRect];
    g_bar.wantsLayer = YES;
    g_bar.layer.backgroundColor = [NSColor controlBackgroundColor].CGColor;

    // Nav row and address bar at the top of the sidebar.
    g_nav = [[NSView alloc] initWithFrame:NSZeroRect];
    CGFloat x = 8;
    NSArray* navButtons = @[ @[ @"<", @"goBack:" ], @[ @">", @"goForward:" ],
                             @[ @"R", @"reload:" ] ];
    for (NSArray* spec in navButtons) {
      NSButton* b = [NSButton buttonWithTitle:spec[0] target:actions
                                       action:NSSelectorFromString(spec[1])];
      b.bezelStyle = NSBezelStyleRecessed;
      b.frame = NSMakeRect(x, 40, 32, 24);
      [g_nav addSubview:b];
      x += 38;
    }
    g_address = [[NSTextField alloc] initWithFrame:NSMakeRect(8, 8, 200, 24)];
    g_address.autoresizingMask = NSViewWidthSizable;
    g_address.placeholderString = @"Search or enter address";
    g_address.target = actions;
    g_address.action = @selector(submitAddress:);
    [g_nav addSubview:g_address];

    g_content = [[NSView alloc] initWithFrame:NSZeroRect];
    [root addSubview:g_bar];
    [root addSubview:g_nav];
    [root addSubview:g_content];

    g_new_button = [NSButton buttonWithTitle:@"+ New Tab"
                                      target:actions
                                      action:@selector(newTab:)];
    g_new_button.bezelStyle = NSBezelStyleRecessed;
    [g_bar addSubview:g_new_button];

    g_downloads = [NSButton buttonWithTitle:@"Downloads"
                                     target:actions
                                     action:@selector(showDownloads:)];
    g_downloads.bezelStyle = NSBezelStyleRecessed;
    [g_bar addSubview:g_downloads];

    g_spaces = [NSButton buttonWithTitle:@"Spaces"
                                  target:actions
                                  action:@selector(showSpaces:)];
    g_spaces.bezelStyle = NSBezelStyleRecessed;
    [g_bar addSubview:g_spaces];

    LayoutChrome();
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

#import <AppKit/AppKit.h>
#import "canvas.h"

@class SumiApp;
@interface SumiWindow : NSWindowController <NSWindowDelegate, NSToolbarDelegate, NSSearchFieldDelegate>
@property(nonatomic, weak) SumiApp *host;
@property(nonatomic, readonly) NSURL *URL;
@property(nonatomic, readonly) SumiCanvas *canvas;
@property(nonatomic, readonly) BOOL busy;
- (instancetype)initWithHost:(SumiApp *)host;
- (void)loadURL:(NSURL *)url page:(uint32_t)page;
- (BOOL)canDiscard;
@end

@interface SumiApp : NSObject <NSApplicationDelegate>
- (void)openURLs:(NSArray<NSURL *> *)urls;
- (void)presentURL:(NSURL *)url page:(uint32_t)page;
- (void)closed:(SumiWindow *)controller;
- (void)openFiles:(id)sender;
@end

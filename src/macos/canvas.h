// SPDX-License-Identifier: AGPL-3.0-only
#import <AppKit/AppKit.h>

typedef struct SumiDoc SumiDoc;

NS_ASSUME_NONNULL_BEGIN

@interface SumiCanvas : NSScrollView

// UI methods and completions run on the main thread. Page indices start at zero.
- (instancetype)initWithFrame:(NSRect)frame URL:(NSURL *)url
                        ready:(void (^)(NSError * _Nullable error))ready;
@property(nonatomic, readonly) uint32_t pageCount;
@property(nonatomic, readonly) uint32_t currentPage;
@property(nonatomic, readonly) CGFloat zoomScale;
@property(nonatomic, readonly) BOOL hasDisplayedPage;
@property(nonatomic, readonly) BOOL hasMarks;
@property(nonatomic, readonly) BOOL hasUnsavedMarks;
@property(nonatomic, readonly) NSString *selectedText;
@property(nonatomic, copy, nullable) void (^stateDidChange)(void);

- (void)zoomBy:(CGFloat)factor;
- (void)fitWidth;
- (void)goToPage:(uint32_t)page;
- (void)findText:(NSString *)query backwards:(BOOL)backwards completion:(void (^)(BOOL found))done;
- (void)addHighlight:(NSInteger)color completion:(void (^)(NSError * _Nullable error))done;
- (void)addUnderline:(NSInteger)color completion:(void (^)(NSError * _Nullable error))done;
- (void)undoMark;
- (void)saveHighlightsToURL:(NSURL *)url completion:(void (^)(NSError * _Nullable error))done;
- (void)chooseSignatureArea:(void (^)(uint32_t page, NSRect normalizedTopLeftRect))chosen;
@property(nonatomic, readonly) BOOL isPlacing;
- (void)cancelPlacement;

// The document pointer is valid only during operation, on its serial worker queue.
- (void)withDocument:(void (^)(SumiDoc *doc))operation completion:(void (^)(void))done;
@end

NS_ASSUME_NONNULL_END

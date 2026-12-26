// NSOpenPanel and NSSavePanel on top of the iPad's file picker. Files are copied in, not opened in place.
#import <UIKit/UIKit.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#import "ShimBase.h"

// Picked files are kept, as a plug-in may remember their path. The App Group is used when there is one.
static NSURL *NewFolder(void) {
    NSFileManager *files = NSFileManager.defaultManager;
    NSArray *listed = [NSBundle.mainBundle objectForInfoDictionaryKey:@"ALTAppGroups"] ?: @[];
    NSURL *root = nil;
    for (NSString *group in [listed arrayByAddingObject:@"group.com.sassy200.vst3host"])
        if ((root = [files containerURLForSecurityApplicationGroupIdentifier:group])) break;
    if (!root) root = [files URLsForDirectory:NSApplicationSupportDirectory inDomains:NSUserDomainMask].firstObject;
    NSURL *folder = [root URLByAppendingPathComponent:[@"Content/Picked/" stringByAppendingString:NSUUID.UUID.UUIDString] isDirectory:YES];
    [files createDirectoryAtURL:folder withIntermediateDirectories:YES attributes:nil error:NULL];
    return folder;
}

// Only the host knows which view controller can present, so it is asked to.
static BOOL Present(UIViewController *picker) {
    [NSNotificationCenter.defaultCenter postNotificationName:@"SHPresent" object:picker];
    return picker.presentingViewController != nil;
}

SHIM_EXPORT
@interface NSSavePanel : SHStub <UIDocumentPickerDelegate>
@property (copy) NSString *nameFieldStringValue;
@property BOOL allowsMultipleSelection;
@property BOOL canChooseDirectories;
@property BOOL canChooseFiles;
@property (strong) NSURL *URL;
@property (strong) NSArray<NSURL *> *URLs;
@property (strong) UIDocumentPickerViewController *picker;
@property (copy) void (^handler)(NSInteger);
@end

@implementation NSSavePanel
+ (instancetype)savePanel { return [self new]; }
- (instancetype)init {
    if ((self = [super init])) self.canChooseFiles = YES;
    return self;
}
// The plug-in writes the file after it is told OK, so it is offered for saving a moment later.
- (void)beginWithCompletionHandler:(void (^)(NSInteger))done {
    NSURL *folder = NewFolder();
    NSString *name = self.nameFieldStringValue.length ? self.nameFieldStringValue : @"Export";
    self.URL = [folder URLByAppendingPathComponent:name];
    if (done) done(1);
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC / 2), dispatch_get_main_queue(), ^{
        // The plug-in may have added an extension, so whatever is in the folder is offered.
        NSArray<NSURL *> *written = [NSFileManager.defaultManager contentsOfDirectoryAtURL:folder
            includingPropertiesForKeys:nil options:0 error:NULL];
        if (written.count) Present([[UIDocumentPickerViewController alloc] initForExportingURLs:written asCopy:YES]);
    });
}
- (void)beginSheetModalForWindow:(id)window completionHandler:(void (^)(NSInteger))done {
    [self beginWithCompletionHandler:done];
}
- (NSInteger)runModal {
    [self beginWithCompletionHandler:nil];
    return 1;
}
- (void)close {
    self.handler = nil;
    if (self.picker.presentingViewController) [self.picker dismissViewControllerAnimated:YES completion:nil];
}
- (void)cancel:(id)sender { [self close]; }
- (void)orderOut:(id)sender { [self close]; }
@end

SHIM_EXPORT
@interface NSOpenPanel : NSSavePanel
@end

@implementation NSOpenPanel
+ (instancetype)openPanel { return [self new]; }
// A folder cannot be opened in place, so its files are picked and copied into a new one.
- (BOOL)wantsFolder { return self.canChooseDirectories && !self.canChooseFiles; }
- (void)beginWithCompletionHandler:(void (^)(NSInteger))done {
    UIDocumentPickerViewController *picker =
        [[UIDocumentPickerViewController alloc] initForOpeningContentTypes:@[UTTypeData] asCopy:YES];
    picker.allowsMultipleSelection = self.allowsMultipleSelection || [self wantsFolder];
    picker.delegate = self;
    self.picker = picker;
    self.handler = done;
    if (!Present(picker)) [self finish:@[]];
}
- (void)finish:(NSArray<NSURL *> *)picked {
    void (^done)(NSInteger) = self.handler;
    if (!done) return;
    self.handler = nil;
    NSURL *folder = picked.count ? NewFolder() : nil;
    NSMutableArray<NSURL *> *kept = [NSMutableArray array];
    for (NSURL *url in picked) {
        NSURL *to = [folder URLByAppendingPathComponent:url.lastPathComponent];
        if ([NSFileManager.defaultManager copyItemAtURL:url toURL:to error:NULL]) [kept addObject:to];
    }
    BOOL asFolder = [self wantsFolder] && kept.count;
    self.URLs = asFolder ? @[folder] : kept;
    self.URL = self.URLs.firstObject;
    done(kept.count ? 1 : 0);
}
- (void)documentPicker:(UIDocumentPickerViewController *)picker didPickDocumentsAtURLs:(NSArray<NSURL *> *)urls { [self finish:urls]; }
- (void)documentPickerWasCancelled:(UIDocumentPickerViewController *)picker { [self finish:@[]]; }
// Many plug-ins wait here for the answer, so the run loop is kept turning until there is one.
- (NSInteger)runModal {
    __block NSInteger result = -1;
    [self beginWithCompletionHandler:^(NSInteger r) { result = r; }];
    NSDate *gone = nil;
    while (result < 0 && (!gone || -gone.timeIntervalSinceNow < 10)) {
        @autoreleasepool {
            [NSRunLoop.currentRunLoop runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.05]];
        }
        if (self.picker.presentingViewController) gone = nil;
        else if (!gone) gone = [NSDate date];
    }
    if (result < 0) self.handler = nil;
    return result > 0 ? 1 : 0;
}
@end

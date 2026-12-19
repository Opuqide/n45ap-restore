#import "firmware.h"
#import <CommonCrypto/CommonDigest.h>
#import <MobileDevice/MobileDevice.h>
#import <MobileDevice/AMRestore.h>
#import <MobileDevice/AMRestorePrivate.h>

NSError *R114Error(NSInteger code, NSString *format, ...) {
    va_list args;
    va_start(args, format);
    NSString *message = [[NSString alloc] initWithFormat:format arguments:args];
    va_end(args);
    return [NSError errorWithDomain:@"restore114" code:code
                           userInfo:@{NSLocalizedDescriptionKey: message}];
}

@interface Firmware ()
@property (readwrite) NSString *bundlePath, *version, *build, *productType, *wtf, *ibss,
    *kernelCache, *ramdisk, *systemImage, *norDirectory, *deviceTree;
@property (readwrite) BOOL isSupported;
@end

// Every 1.1.x release for the 1st-generation iPod touch. The SHA-1 alone identifies one;
// Restore.plist cannot, since 1.1.2's gives its product type as "N45AP".
static const struct { const char *version, *build, *sha1; } kReleases[] = {
    {"1.1",   "3A101a", "9b0d83c7f8b4328174a3f31e0e93f60e591ae143"},
    {"1.1.1", "3A110a", "84bbc6ea8bf29745195bc9926c1874f7c2a36f32"},
    {"1.1.2", "3B48b",  "108d8ffe9ea75e61cd5e57170ad388b7fa00d923"},
    {"1.1.3", "4A93",   "8dca23eec69d5ae58fbf3d4a23276e46cbb2e3c6"},
    {"1.1.4", "4A102",  "c148d1eb1c979bb6434175411d4a372103a4fdd2"},
    {"1.1.5", "4B1",    "1b818911316e4248ee01d3ec67f9d39afc3db240"},
};

@implementation Firmware

+ (NSString *)supportedReleases {
    NSMutableString *list = [NSMutableString string];
    for (size_t i = 0; i < sizeof kReleases / sizeof *kReleases; i++)
        [list appendFormat:@"  %-6s iPod1,1_%s_%s_Restore.ipsw\n", kReleases[i].version,
                           kReleases[i].version, kReleases[i].build];
    return list;
}

+ (NSString *)sha1OfFile:(NSString *)path error:(NSError **)error {
    NSFileHandle *file = [NSFileHandle fileHandleForReadingFromURL:[NSURL fileURLWithPath:path]
                                                             error:error];
    if (!file) return nil;
    CC_SHA1_CTX ctx;
    CC_SHA1_Init(&ctx);
    for (BOOL more = YES; more;) {
        @autoreleasepool {
            NSError *readError = nil;
            NSData *chunk = [file readDataUpToLength:1 << 20 error:&readError];
            if (!chunk) {
                if (error) *error = R114Error(1, @"Could not read %@: %@", path,
                                              readError.localizedDescription);
                return nil;
            }
            CC_SHA1_Update(&ctx, chunk.bytes, (CC_LONG)chunk.length);
            more = chunk.length > 0;
        }
    }
    unsigned char digest[CC_SHA1_DIGEST_LENGTH];
    CC_SHA1_Final(digest, &ctx);
    NSMutableString *hex = [NSMutableString string];
    for (int i = 0; i < CC_SHA1_DIGEST_LENGTH; i++) [hex appendFormat:@"%02x", digest[i]];
    return hex;
}

/// Returns the tool's exit status, or -1 if it could not be started.
static int runTool(NSString *path, NSArray *arguments) {
    NSTask *task = [NSTask new];
    task.executableURL = [NSURL fileURLWithPath:path];
    task.arguments = arguments;
    if (![task launchAndReturnError:nil]) return -1;
    [task waitUntilExit];
    return task.terminationStatus;
}

static BOOL extract(NSString *ipsw, NSString *dir, NSError **error) {
    int status = runTool(@"/usr/bin/ditto", @[@"-x", @"-k", ipsw, dir]);
    // 1.1 to 1.1.2 contain a read-only folder, which could not be deleted afterwards.
    if ([NSFileManager.defaultManager fileExistsAtPath:dir]) runTool(@"/bin/chmod", @[@"-R", @"u+rwX", dir]);
    if (status == 0) return YES;
    if (error) *error = R114Error(1, @"Could not extract %@ (ditto exited with %d)", ipsw, status);
    return NO;
}

static BOOL hasMagic(NSString *path, NSArray<NSString *> *magics) {
    NSData *head = [[NSFileHandle fileHandleForReadingAtPath:path] readDataUpToLength:4 error:nil];
    for (NSString *magic in magics)
        if ([head isEqual:[magic dataUsingEncoding:NSASCIIStringEncoding]]) return YES;
    return NO;
}

+ (instancetype)firmwareWithIPSW:(NSString *)ipsw workDir:(NSString *)workDir
                             wtf:(NSString *)wtfOverride error:(NSError **)error {
    NSString *sha1 = [self sha1OfFile:ipsw error:error];
    if (!sha1 || !extract(ipsw, workDir, error)) return nil;

    Firmware *fw = [self new];
    fw.bundlePath = workDir;
    if (![fw resolveWithWTF:wtfOverride error:error]) return nil;
    for (size_t i = 0; i < sizeof kReleases / sizeof *kReleases; i++)
        if ([sha1 isEqual:@(kReleases[i].sha1)]) fw.isSupported = YES;
    return fw;
}

- (BOOL)resolveWithWTF:(NSString *)wtfOverride error:(NSError **)error {
    NSFileManager *fm = NSFileManager.defaultManager;
    NSString *plistPath = [self.bundlePath stringByAppendingPathComponent:@"Restore.plist"];
    NSDictionary *plist = [NSDictionary dictionaryWithContentsOfFile:plistPath];
    if (!plist) {
        if (error) *error = R114Error(1, @"This IPSW has no readable Restore.plist");
        return NO;
    }
    self.version = plist[@"ProductVersion"];
    self.build = plist[@"ProductBuildVersion"];
    self.productType = plist[@"ProductType"] ?: [plist[@"SupportedProductTypes"] firstObject];

    // Let the restore library resolve its own paths, so this check sees exactly
    // what the restore will use.
    CFStringRef kernel = NULL, ramdisk = NULL, firmwareDir = NULL;
    int rc = AMRestoreCreatePathsForBundle((__bridge CFStringRef)self.bundlePath, (__bridge CFStringRef)kPlatform,
                                           (__bridge CFStringRef)kTarget, kAMRestoreKernelCacheRelease,
                                           CFSTR("User"), &kernel, &ramdisk, &firmwareDir);
    self.kernelCache = CFBridgingRelease(kernel);
    self.ramdisk = CFBridgingRelease(ramdisk);
    NSString *fwDir = CFBridgingRelease(firmwareDir);
    if (rc != 0 || !fwDir) {
        if (error) *error = R114Error(rc, @"The restore library could not read this bundle (error %d)", rc);
        return NO;
    }
    self.systemImage = CFBridgingRelease(AMRestoreCopySystemRestoreImagePath(
        (__bridge CFStringRef)self.bundlePath, CFSTR("User"), (__bridge CFStringRef)kTarget));

    self.norDirectory = [fwDir stringByAppendingPathComponent:@"all_flash/all_flash.n45ap.production"];
    NSString *manifest = [NSString stringWithContentsOfFile:[self.norDirectory stringByAppendingPathComponent:@"manifest"]
                                                   encoding:NSUTF8StringEncoding error:nil];
    NSMutableArray *missing = [NSMutableArray array];
    for (NSString *line in [manifest componentsSeparatedByCharactersInSet:NSCharacterSet.newlineCharacterSet]) {
        if (!line.length) continue;
        NSString *path = [self.norDirectory stringByAppendingPathComponent:line];
        if (![fm fileExistsAtPath:path]) [missing addObject:path.lastPathComponent];
        if ([line hasPrefix:@"DeviceTree."]) self.deviceTree = path;
    }

    self.ibss = [fwDir stringByAppendingPathComponent:@"dfu/iBSS.n45ap.RELEASE.dfu"];
    self.wtf = wtfOverride ?: [fwDir stringByAppendingPathComponent:@"dfu/WTF.s5l8900xall.RELEASE.dfu"];

    NSDictionary *required = @{
        @"restore kernelcache": self.kernelCache ?: @"", @"restore ramdisk": self.ramdisk ?: @"",
        @"system image": self.systemImage ?: @"", @"device tree": self.deviceTree ?: @"",
        @"WTF.s5l8900xall.RELEASE.dfu (pass one with --wtf)": self.wtf, @"iBSS.n45ap.RELEASE.dfu": self.ibss};
    for (NSString *name in required) {
        BOOL isDir = NO;
        if (![fm fileExistsAtPath:required[name] isDirectory:&isDir] || isDir) [missing addObject:name];
    }
    if (missing.count) {
        if (error) *error = R114Error(1, @"The bundle is missing: %@", [missing componentsJoinedByString:@", "]);
        return NO;
    }
    // The bootrom only takes the "8900" container. iBSS is loaded by WTF, and
    // later releases ship it as a bare IMG2/IMG3 (little-endian magic).
    NSString *badFile = !hasMagic(self.wtf, @[@"8900"]) ? self.wtf
                      : !hasMagic(self.ibss, @[@"8900", @"2gmI", @"3gmI"]) ? self.ibss : nil;
    if (badFile) {
        if (error) *error = R114Error(1, @"%@ is not an S5L8900 DFU image", badFile.lastPathComponent);
        return NO;
    }
    return YES;
}

- (NSMutableDictionary *)restoreOptions {
    NSMutableDictionary *options = CFBridgingRelease(AMRestoreCreateDefaultOptions(NULL));
    options[(__bridge id)kAMRestoreOptionsRestoreBundlePath] = self.bundlePath;
    options[(__bridge id)kAMRestoreOptionsBoardConfig] = kBoardConfig;
    // Nothing for S5L8900 was ever personalized, so stay off the signing-server path.
    options[(__bridge id)kAMRestoreOptionsIsLegacy] = @YES;
    // On by default; it enables personalization, and an iPod has no baseband.
    options[(__bridge id)kAMRestoreOptionsUpdateBaseband] = @NO;
    return options;
}

- (NSString *)summary {
    NSMutableString *s = [NSMutableString stringWithFormat:@"Firmware   %@ (%@) for %@\n",
                          self.version, self.build, self.productType];
    NSArray *rows = @[@[@"DFU pass 1", self.wtf], @[@"DFU pass 2", self.ibss], @[@"Ramdisk", self.ramdisk],
                      @[@"DeviceTree", self.deviceTree], @[@"Kernel", self.kernelCache],
                      @[@"System", self.systemImage], @[@"NOR", self.norDirectory]];
    for (NSArray *row in rows) {
        NSString *path = row[1];
        NSString *shown = [path hasPrefix:self.bundlePath] ? [path substringFromIndex:self.bundlePath.length + 1] : path;
        [s appendFormat:@"%-10s %@\n", [row[0] UTF8String], shown];
    }
    return s;
}
@end

#import <Foundation/Foundation.h>

// iPod touch (1st generation): S5L8900X, board n45ap.
#define kChipID      0x8900u
#define kBoardID     0x02u
#define kBoardConfig @"n45ap"
#define kPlatform    @"s5l8900x"
#define kTarget      @"n45"

#define kFirmwareBuild @"4A102"
#define kFirmwareSHA1  @"c148d1eb1c979bb6434175411d4a372103a4fdd2"

NSError *R114Error(NSInteger code, NSString *format, ...) NS_FORMAT_FUNCTION(2, 3);

/// An extracted restore bundle, with every file the restore needs resolved and
/// confirmed to exist.
@interface Firmware : NSObject
@property (readonly) NSString *bundlePath;
@property (readonly) NSString *version, *build, *productType;
@property (readonly) NSString *wtf;          // generic S5L8900X first-stage DFU file
@property (readonly) NSString *ibss;         // n45ap second-stage DFU file
@property (readonly) NSString *kernelCache, *ramdisk, *systemImage, *norDirectory, *deviceTree;
@property (readonly) BOOL isTargetBuild;     // SHA-1 and build both match 1.1.4

+ (NSString *)sha1OfFile:(NSString *)path error:(NSError **)error;

/// Extracts `ipsw` into `workDir` (which must not exist) and resolves it.
+ (instancetype)firmwareWithIPSW:(NSString *)ipsw workDir:(NSString *)workDir
                             wtf:(NSString *)wtfOverride error:(NSError **)error;

/// Restore options shared by all stages.
- (NSMutableDictionary *)restoreOptions;
- (NSString *)summary;
@end

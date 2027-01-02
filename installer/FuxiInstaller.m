// FuxiInstaller.m — built-in IPA installer for Xiaomi 13 (fuxi) iOS 27.
// A UIKit "app installer" that accepts signed, unsigned, fakesigned or expired
// IPAs, shows the bundle identity/signature/permissions before installing and
// hands the package to MobileInstallation (LSApplicationWorkspace). The
// UniXNU AppSync adapter on device repairs ad-hoc signatures and trusts the
// validated code for the current boot.
#import <UIKit/UIKit.h>
#import <Foundation/Foundation.h>
#import <objc/message.h>
#import <objc/runtime.h>
#import <dlfcn.h>
#import <dispatch/dispatch.h>
#import <zlib.h>
#include <stdlib.h>
#include <errno.h>
#include <sys/stat.h>
#import <stdio.h>
#import <string.h>

#pragma clang diagnostic ignored "-Wdeprecated-declarations"
#pragma clang diagnostic ignored "-Wcast-function-type"
#pragma clang diagnostic ignored "-Wcast-function-type-strict"

static NSString *const FXPErrorDomain = @"org.unixnu.fuxi.installer";
static NSError *FXPError(NSInteger code, NSString *description) {
    return [NSError errorWithDomain:FXPErrorDomain code:code
                           userInfo:@{NSLocalizedDescriptionKey: description ?: @"未知错误"}];
}

static uint16_t fxpLE16(const uint8_t *p) {
    return (uint16_t)(p[0] | ((uint16_t)p[1] << 8));
}

static uint32_t fxpLE32(const uint8_t *p) {
    return (uint32_t)p[0] | ((uint32_t)p[1] << 8) | ((uint32_t)p[2] << 16) | ((uint32_t)p[3] << 24);
}

static uint64_t fxpLE64(const uint8_t *p) {
    return (uint64_t)fxpLE32(p) | ((uint64_t)fxpLE32(p + 4) << 32);
}

static uint32_t fxpBE32(const uint8_t *p) {
    return ((uint32_t)p[0] << 24) | ((uint32_t)p[1] << 16) | ((uint32_t)p[2] << 8) | (uint32_t)p[3];
}

static uint64_t fxpBE64(const uint8_t *p) {
    return ((uint64_t)fxpBE32(p) << 32) | (uint64_t)fxpBE32(p + 4);
}

static NSString *FXPFormatBytes(unsigned long long bytes) {
    return [NSByteCountFormatter stringFromByteCount:(long long)bytes countStyle:NSByteCountFormatterCountStyleFile];
}

// ---------------------------------------------------------------------------
// Minimal zip reader (central directory + stored/deflate entries)
// ---------------------------------------------------------------------------

@interface FXPZipEntry : NSObject
@property (nonatomic, copy) NSString *path;
@property (nonatomic) uint16_t method;
@property (nonatomic) uint32_t crc;
@property (nonatomic) uint64_t compressedSize;
@property (nonatomic) uint64_t uncompressedSize;
@property (nonatomic) uint64_t localOffset;
@end

@implementation FXPZipEntry
@end

@interface FXPZipArchive : NSObject {
    FILE *_fp;
    uint64_t _fileSize;
}
@property (nonatomic, copy, readonly) NSArray<FXPZipEntry *> *entries;
- (instancetype)initWithPath:(NSString *)path error:(NSError **)error;
- (NSData *)readEntry:(FXPZipEntry *)entry maxLength:(NSUInteger)maxLength error:(NSError **)error;
@end

@implementation FXPZipArchive

- (instancetype)initWithPath:(NSString *)path error:(NSError **)error {
    self = [super init];
    if (!self) return nil;
    _fp = fopen(path.fileSystemRepresentation, "rb");
    if (!_fp) {
        if (error) *error = FXPError(2, @"无法打开安装包文件");
        return nil;
    }
    if (fseeko(_fp, 0, SEEK_END) != 0) {
        if (error) *error = FXPError(2, @"无法读取安装包大小");
        fclose(_fp); _fp = NULL; return nil;
    }
    off_t end = ftello(_fp);
    if (end < 22) {
        if (error) *error = FXPError(3, @"安装包不是有效的 ZIP/IPA 文件");
        fclose(_fp); _fp = NULL; return nil;
    }
    _fileSize = (uint64_t)end;
    size_t tailLen = (size_t)(_fileSize < 66560 ? _fileSize : 66560);
    NSMutableData *tail = [NSMutableData dataWithLength:tailLen];
    if (fseeko(_fp, (off_t)(_fileSize - tailLen), SEEK_SET) != 0 ||
        fread(tail.mutableBytes, 1, tailLen, _fp) != tailLen) {
        if (error) *error = FXPError(3, @"读取 ZIP 目录结尾失败");
        fclose(_fp); _fp = NULL; return nil;
    }
    const uint8_t *tb = tail.bytes;
    NSInteger eocd = -1;
    for (NSInteger i = (NSInteger)tailLen - 22; i >= 0; --i) {
        if (fxpLE32(tb + i) == 0x06054b50u) { eocd = i; break; }
    }
    if (eocd < 0) {
        if (error) *error = FXPError(3, @"找不到 ZIP 中央目录（不是有效 IPA）");
        fclose(_fp); _fp = NULL; return nil;
    }
    uint64_t totalEntries = fxpLE16(tb + eocd + 10);
    uint64_t cdSize = fxpLE32(tb + eocd + 12);
    uint64_t cdOffset = fxpLE32(tb + eocd + 16);
    if ((totalEntries == 0xFFFF || cdSize == 0xFFFFFFFF || cdOffset == 0xFFFFFFFF) && eocd >= 20) {
        // Zip64 end of central directory locator sits directly before the EOCD.
        if (fxpLE32(tb + eocd - 20) == 0x07064b50u) {
            uint64_t z64off = fxpLE64(tb + eocd - 20 + 8);
            uint8_t z[56];
            if (fseeko(_fp, (off_t)z64off, SEEK_SET) == 0 && fread(z, 1, sizeof z, _fp) == sizeof z &&
                fxpLE32(z) == 0x06064b50u) {
                totalEntries = fxpLE64(z + 32);
                cdSize = fxpLE64(z + 40);
                cdOffset = fxpLE64(z + 48);
            }
        }
    }
    if (totalEntries == 0 || totalEntries > 1000000 || cdSize == 0 || cdSize > 256ULL * 1024 * 1024 ||
        cdOffset + cdSize > _fileSize) {
        if (error) *error = FXPError(3, @"ZIP 中央目录无效");
        fclose(_fp); _fp = NULL; return nil;
    }
    NSMutableData *cd = [NSMutableData dataWithLength:(NSUInteger)cdSize];
    if (fseeko(_fp, (off_t)cdOffset, SEEK_SET) != 0 ||
        fread(cd.mutableBytes, 1, (size_t)cdSize, _fp) != cdSize) {
        if (error) *error = FXPError(3, @"读取 ZIP 中央目录失败");
        fclose(_fp); _fp = NULL; return nil;
    }
    const uint8_t *p = cd.bytes;
    NSUInteger pos = 0;
    NSMutableArray<FXPZipEntry *> *list = [NSMutableArray array];
    for (uint64_t index = 0; index < totalEntries; ++index) {
        if (pos + 46 > cd.length || fxpLE32(p + pos) != 0x02014b50u) break;
        const uint8_t *e = p + pos;
        uint16_t method = fxpLE16(e + 10);
        uint32_t crc = fxpLE32(e + 16);
        uint64_t comp = fxpLE32(e + 20);
        uint64_t uncomp = fxpLE32(e + 24);
        uint16_t nameLen = fxpLE16(e + 28);
        uint16_t extraLen = fxpLE16(e + 30);
        uint16_t commentLen = fxpLE16(e + 32);
        uint64_t localOffset = fxpLE32(e + 42);
        NSUInteger recLen = 46u + (NSUInteger)nameLen + (NSUInteger)extraLen + (NSUInteger)commentLen;
        if (pos + recLen > cd.length) break;
        const uint8_t *nameBytes = e + 46;
        const uint8_t *extra = nameBytes + nameLen;
        NSUInteger extraPos = 0;
        while (extraPos + 4 <= extraLen) {
            uint16_t fieldId = fxpLE16(extra + extraPos);
            uint16_t fieldSize = fxpLE16(extra + extraPos + 2);
            extraPos += 4;
            if (extraPos + fieldSize > extraLen) break;
            if (fieldId == 0x0001) {
                const uint8_t *z = extra + extraPos;
                NSUInteger zpos = 0;
                if (uncomp == 0xFFFFFFFFULL && zpos + 8 <= fieldSize) { uncomp = fxpLE64(z + zpos); zpos += 8; }
                if (comp == 0xFFFFFFFFULL && zpos + 8 <= fieldSize) { comp = fxpLE64(z + zpos); zpos += 8; }
                if (localOffset == 0xFFFFFFFFULL && zpos + 8 <= fieldSize) { localOffset = fxpLE64(z + zpos); zpos += 8; }
            }
            extraPos += fieldSize;
        }
        NSString *name = [[NSString alloc] initWithBytes:nameBytes length:nameLen encoding:NSUTF8StringEncoding];
        if (!name) name = [[NSString alloc] initWithBytes:nameBytes length:nameLen encoding:NSISOLatin1StringEncoding];
        if (name.length) {
            FXPZipEntry *entry = [[FXPZipEntry alloc] init];
            entry.path = name;
            entry.method = method;
            entry.crc = crc;
            entry.compressedSize = comp;
            entry.uncompressedSize = uncomp;
            entry.localOffset = localOffset;
            [list addObject:entry];
        }
        pos += recLen;
    }
    _entries = [list copy];
    if (_entries.count == 0) {
        if (error) *error = FXPError(3, @"ZIP 中没有文件");
        fclose(_fp); _fp = NULL; return nil;
    }
    return self;
}

- (void)dealloc {
    if (_fp) fclose(_fp);
}

- (NSData *)readEntry:(FXPZipEntry *)entry maxLength:(NSUInteger)maxLength error:(NSError **)error {
    if (!_fp || !entry) {
        if (error) *error = FXPError(4, @"安装包文件未打开");
        return nil;
    }
    uint8_t hdr[30];
    if (fseeko(_fp, (off_t)entry.localOffset, SEEK_SET) != 0 || fread(hdr, 1, 30, _fp) != 30 ||
        fxpLE32(hdr) != 0x04034b50u) {
        if (error) *error = FXPError(5, @"ZIP 文件头损坏");
        return nil;
    }
    uint64_t dataOffset = entry.localOffset + 30ULL + fxpLE16(hdr + 26) + fxpLE16(hdr + 28);
    if (fseeko(_fp, (off_t)dataOffset, SEEK_SET) != 0) {
        if (error) *error = FXPError(5, @"无法定位 ZIP 文件数据");
        return nil;
    }
    NSUInteger cap = maxLength ? maxLength : (NSUInteger)(256ULL * 1024 * 1024);
    if (entry.method == 0) {
        uint64_t want = entry.compressedSize < (uint64_t)cap ? entry.compressedSize : (uint64_t)cap;
        NSMutableData *out = [NSMutableData dataWithLength:(NSUInteger)want];
        if (want && fread(out.mutableBytes, 1, (size_t)want, _fp) != (size_t)want) {
            if (error) *error = FXPError(5, @"读取 ZIP 文件数据失败");
            return nil;
        }
        return out;
    }
    if (entry.method != 8) {
        if (error) *error = FXPError(5, [NSString stringWithFormat:@"不支持的 ZIP 压缩方式 %d", (int)entry.method]);
        return nil;
    }
    NSMutableData *out = [NSMutableData dataWithLength:cap];
    z_stream strm;
    memset(&strm, 0, sizeof strm);
    if (inflateInit2(&strm, -MAX_WBITS) != Z_OK) {
        if (error) *error = FXPError(6, @"无法初始化解压器");
        return nil;
    }
    uint8_t *inbuf = (uint8_t *)malloc(65536);
    if (!inbuf) {
        inflateEnd(&strm);
        if (error) *error = FXPError(6, @"内存不足");
        return nil;
    }
    uint64_t remaining = entry.compressedSize;
    NSUInteger produced = 0;
    BOOL done = NO;
    BOOL failed = NO;
    while (!done && !failed && remaining > 0 && produced < cap) {
        size_t want = remaining > 65536 ? 65536 : (size_t)remaining;
        size_t got = fread(inbuf, 1, want, _fp);
        if (got == 0) { failed = YES; break; }
        remaining -= got;
        strm.next_in = inbuf;
        strm.avail_in = (uInt)got;
        while (strm.avail_in > 0 && produced < cap) {
            strm.next_out = ((uint8_t *)out.mutableBytes) + produced;
            strm.avail_out = (uInt)(cap - produced);
            int rc = inflate(&strm, Z_NO_FLUSH);
            produced = cap - strm.avail_out;
            if (rc == Z_STREAM_END) { done = YES; break; }
            if (rc != Z_OK && rc != Z_BUF_ERROR) { failed = YES; break; }
            if (strm.avail_out == 0) break;
            if (rc == Z_BUF_ERROR || strm.avail_in == 0) break;
        }
        if (done) break;
    }
    free(inbuf);
    inflateEnd(&strm);
    if (failed) {
        if (error) *error = FXPError(6, @"解压安装包条目失败");
        return nil;
    }
    [out setLength:produced];
    return out;
}

@end

// ---------------------------------------------------------------------------
// Mach-O header inspection (architectures, code signature presence, encryption)
// ---------------------------------------------------------------------------

@interface FXPMachOInfo : NSObject
@property (nonatomic) BOOL parsed;
@property (nonatomic) BOOL hasSignature;
@property (nonatomic) BOOL encrypted;
@property (nonatomic, copy) NSString *minimumOS;
@property (nonatomic, copy) NSString *architectures;
@end

@implementation FXPMachOInfo
@end

static NSString *FXPCPUName(uint32_t cpuType, uint32_t cpuSubtype) {
    if (cpuType == 0x0100000c) return ((cpuSubtype & 0x00ffffffu) == 2) ? @"arm64e" : @"arm64";
    if (cpuType == 0x0200000c) return @"arm64_32";
    if (cpuType == 0x01000007) return @"x86_64";
    if (cpuType == 7) return @"i386";
    if (cpuType == 12) return @"arm";
    return [NSString stringWithFormat:@"cpu 0x%x", cpuType];
}

static NSString *FXPVersionString(uint32_t v) {
    unsigned major = v >> 16, minor = (v >> 8) & 0xff, patch = v & 0xff;
    if (patch) return [NSString stringWithFormat:@"%u.%u.%u", major, minor, patch];
    return [NSString stringWithFormat:@"%u.%u", major, minor];
}

static void FXPParseThinMachO(const uint8_t *p, NSUInteger avail, BOOL is64, FXPMachOInfo *info) {
    NSUInteger headerSize = is64 ? 32 : 28;
    if (avail < headerSize) return;
    uint32_t cpuType = fxpLE32(p + 4);
    uint32_t cpuSubtype = fxpLE32(p + 8);
    if (!info.architectures.length) info.architectures = FXPCPUName(cpuType, cpuSubtype);
    uint32_t ncmds = fxpLE32(p + 16);
    uint32_t sizeofcmds = fxpLE32(p + 20);
    uint64_t end64 = (uint64_t)headerSize + sizeofcmds;
    NSUInteger end = end64 < avail ? (NSUInteger)end64 : avail;
    NSUInteger off = headerSize;
    for (uint32_t i = 0; i < ncmds; ++i) {
        if (off + 8 > end) break;
        uint32_t cmd = fxpLE32(p + off);
        uint32_t cmdsize = fxpLE32(p + off + 4);
        if (cmdsize < 8 || off + cmdsize > end) break;
        if (cmd == 0x1du) { // LC_CODE_SIGNATURE
            info.hasSignature = YES;
        } else if (cmd == 0x2cu && cmdsize >= 20) { // LC_ENCRYPTION_INFO_64
            if (fxpLE32(p + off + 16) != 0) info.encrypted = YES;
        } else if (cmd == 0x32u && cmdsize >= 16) { // LC_BUILD_VERSION
            if (!info.minimumOS.length) info.minimumOS = FXPVersionString(fxpLE32(p + off + 12));
        } else if (cmd == 0x25u && cmdsize >= 12) { // LC_VERSION_MIN_IPHONEOS
            if (!info.minimumOS.length) info.minimumOS = FXPVersionString(fxpLE32(p + off + 8));
        }
        off += cmdsize;
    }
    info.parsed = YES;
}

static FXPMachOInfo *FXPAnalyzeMachO(NSData *data) {
    FXPMachOInfo *info = [[FXPMachOInfo alloc] init];
    if (!data.length) return info;
    const uint8_t *b = data.bytes;
    NSUInteger len = data.length;
    if (len < 28) return info;
    uint32_t leMagic = fxpLE32(b);
    uint32_t beMagic = fxpBE32(b);
    if (leMagic == 0xfeedfacf || leMagic == 0xfeedface) {
        FXPParseThinMachO(b, len, leMagic == 0xfeedfacf, info);
        return info;
    }
    if (beMagic == 0xcafebabe || beMagic == 0xcafebabf) {
        BOOL fat64 = beMagic == 0xcafebabf;
        uint32_t n = fxpBE32(b + 4);
        if (n == 0 || n > 32) return info;
        NSUInteger entSize = fat64 ? 32 : 20;
        NSMutableArray<NSString *> *names = [NSMutableArray array];
        uint64_t chosenOffset = 0, chosenSize = 0;
        int bestRank = 0;
        for (uint32_t i = 0; i < n; ++i) {
            NSUInteger at = 8 + (NSUInteger)i * entSize;
            if (at + entSize > len) break;
            uint32_t cpuType = fxpBE32(b + at);
            uint32_t cpuSubtype = fxpBE32(b + at + 4);
            uint64_t sliceOffset = fat64 ? fxpBE64(b + at + 8) : fxpBE32(b + at + 8);
            uint64_t sliceSize = fat64 ? fxpBE64(b + at + 16) : fxpBE32(b + at + 12);
            NSString *name = FXPCPUName(cpuType, cpuSubtype);
            if (![names containsObject:name]) [names addObject:name];
            int rank = 1;
            if (cpuType == 0x0100000c && (cpuSubtype & 0x00ffffffu) == 2) rank = 3;
            else if (cpuType == 0x0100000c) rank = 2;
            if (rank > bestRank) { bestRank = rank; chosenOffset = sliceOffset; chosenSize = sliceSize; }
        }
        info.architectures = [names componentsJoinedByString:@" / "];
        if (chosenSize && chosenOffset < len) {
            NSUInteger avail = (NSUInteger)((len - chosenOffset < chosenSize) ? (len - chosenOffset) : chosenSize);
            uint32_t sliceMagic = (avail >= 4) ? fxpLE32(b + chosenOffset) : 0;
            FXPParseThinMachO(b + chosenOffset, avail, sliceMagic == 0xfeedfacf, info);
        }
        return info;
    }
    return info;
}

// ---------------------------------------------------------------------------
// IPA metadata
// ---------------------------------------------------------------------------

@interface FXPAppInfo : NSObject
@property (nonatomic, copy) NSString *ipaPath;
@property (nonatomic, copy) NSString *appDirectory;
@property (nonatomic, copy) NSString *displayName;
@property (nonatomic, copy) NSString *bundleIdentifier;
@property (nonatomic, copy) NSString *version;
@property (nonatomic, copy) NSString *buildVersion;
@property (nonatomic, copy) NSString *minimumOS;
@property (nonatomic, copy) NSString *executableName;
@property (nonatomic, copy) NSString *architectures;
@property (nonatomic, copy) NSString *signatureSummary;
@property (nonatomic) BOOL hasCodeSignature;
@property (nonatomic) BOOL hasCodeResources;
@property (nonatomic) BOOL encrypted;
@property (nonatomic) unsigned long long ipaSize;
@property (nonatomic, strong) UIImage *icon;
@property (nonatomic, copy) NSArray<NSDictionary<NSString *, NSString *> *> *permissions;
+ (instancetype)infoWithIPAPath:(NSString *)path error:(NSError **)error;
@end

static NSDictionary *FXPReadPlistFile(NSString *path) {
    NSData *data = [NSData dataWithContentsOfFile:path];
    if (!data.length) return nil;
    id plist = [NSPropertyListSerialization propertyListWithData:data options:0 format:NULL error:NULL];
    return [plist isKindOfClass:[NSDictionary class]] ? plist : nil;
}

static NSArray<NSString *> *FXPIconCandidateNames(NSDictionary *info) {
    NSMutableArray *names = [NSMutableArray array];
    void (^addBase)(id) = ^(id base) {
        if (![base isKindOfClass:[NSString class]] || ![(NSString *)base length]) return;
        NSString *s = (NSString *)base;
        if (s.pathExtension.length) { [names addObject:s]; return; }
        [names addObject:[s stringByAppendingString:@"@3x.png"]];
        [names addObject:[s stringByAppendingString:@"@2x.png"]];
        [names addObject:[s stringByAppendingString:@".png"]];
        [names addObject:[s stringByAppendingString:@"@3x~iphone.png"]];
        [names addObject:[s stringByAppendingString:@"@2x~iphone.png"]];
    };
    for (NSString *iconsKey in @[@"CFBundleIcons", @"CFBundleIcons~ipad"]) {
        id icons = info[iconsKey];
        if (![icons isKindOfClass:[NSDictionary class]]) continue;
        id primary = ((NSDictionary *)icons)[@"CFBundlePrimaryIcon"];
        if (![primary isKindOfClass:[NSDictionary class]]) continue;
        id files = ((NSDictionary *)primary)[@"CFBundleIconFiles"];
        if ([files isKindOfClass:[NSArray class]]) {
            for (id f in (NSArray *)files) addBase(f);
        }
        addBase(((NSDictionary *)primary)[@"CFBundleIconName"]);
    }
    id legacy = info[@"CFBundleIconFiles"];
    if ([legacy isKindOfClass:[NSArray class]]) {
        for (id f in (NSArray *)legacy) addBase(f);
    }
    addBase(info[@"CFBundleIconFile"]);
    NSMutableArray *unique = [NSMutableArray array];
    for (NSString *n in names) if (![unique containsObject:n]) [unique addObject:n];
    return unique;
}

static UIImage *FXPLoadBundleIcon(NSString *bundlePath, NSDictionary *info) {
    if (!bundlePath.length) return nil;
    NSFileManager *fm = NSFileManager.defaultManager;
    for (NSString *cand in FXPIconCandidateNames(info)) {
        NSString *full = [bundlePath stringByAppendingPathComponent:cand];
        if ([fm fileExistsAtPath:full]) {
            UIImage *img = [UIImage imageWithContentsOfFile:full];
            if (img) return img;
        }
    }
    NSArray<NSString *> *files = [[fm contentsOfDirectoryAtPath:bundlePath error:NULL]
                                  sortedArrayUsingSelector:@selector(compare:)];
    for (NSString *file in files) {
        NSString *lower = file.lowercaseString;
        if (([lower hasPrefix:@"appicon"] || [lower hasPrefix:@"icon"]) && [lower.pathExtension isEqualToString:@"png"]) {
            UIImage *img = [UIImage imageWithContentsOfFile:[bundlePath stringByAppendingPathComponent:file]];
            if (img) return img;
        }
    }
    return nil;
}

static UIImage *FXPMonogramIcon(NSString *name) {
    NSString *initial = name.length ? [[name substringToIndex:1] uppercaseString] : @"?";
    CGSize size = CGSizeMake(180, 180);
    UIGraphicsImageRendererFormat *format = [UIGraphicsImageRendererFormat defaultFormat];
    format.opaque = NO;
    UIGraphicsImageRenderer *renderer = [[UIGraphicsImageRenderer alloc] initWithSize:size format:format];
    return [renderer imageWithActions:^(UIGraphicsImageRendererContext *context) {
        CGContextRef c = context.CGContext;
        CGRect rect = CGRectMake(0, 0, size.width, size.height);
        UIBezierPath *path = [UIBezierPath bezierPathWithRoundedRect:rect cornerRadius:40];
        [path addClip];
        CGColorSpaceRef space = CGColorSpaceCreateDeviceRGB();
        CGFloat colors[] = { 0.18f, 0.49f, 0.96f, 1.0f, 0.07f, 0.70f, 0.64f, 1.0f };
        CGFloat locations[] = { 0.0f, 1.0f };
        CGGradientRef gradient = CGGradientCreateWithColorComponents(space, colors, locations, 2);
        if (gradient) {
            CGContextDrawLinearGradient(c, gradient, CGPointMake(0, 0), CGPointMake(0, size.height), 0);
            CGGradientRelease(gradient);
        }
        CGColorSpaceRelease(space);
        NSDictionary *attrs = @{
            NSFontAttributeName: [UIFont systemFontOfSize:92 weight:UIFontWeightBold],
            NSForegroundColorAttributeName: [UIColor colorWithWhite:1.0 alpha:0.96]
        };
        CGSize textSize = [initial sizeWithAttributes:attrs];
        [initial drawAtPoint:CGPointMake((size.width - textSize.width) / 2.0,
                                         (size.height - textSize.height) / 2.0 - 2.0)
              withAttributes:attrs];
    }];
}

static NSString *FXPPermissionTitle(NSString *key) {
    static NSDictionary<NSString *, NSString *> *map;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        map = @{
            @"NSCameraUsageDescription": @"相机",
            @"NSMicrophoneUsageDescription": @"麦克风",
            @"NSPhotoLibraryUsageDescription": @"照片图库（读取）",
            @"NSPhotoLibraryAddUsageDescription": @"照片图库（写入）",
            @"NSLocationWhenInUseUsageDescription": @"位置信息（使用期间）",
            @"NSLocationAlwaysUsageDescription": @"位置信息（始终）",
            @"NSLocationAlwaysAndWhenInUseUsageDescription": @"位置信息（始终）",
            @"NSContactsUsageDescription": @"通讯录",
            @"NSCalendarsUsageDescription": @"日历",
            @"NSRemindersUsageDescription": @"提醒事项",
            @"NSBluetoothAlwaysUsageDescription": @"蓝牙",
            @"NSBluetoothPeripheralUsageDescription": @"蓝牙外设",
            @"NSFaceIDUsageDescription": @"面容 ID",
            @"NSSpeechRecognitionUsageDescription": @"语音识别",
            @"NSMotionUsageDescription": @"运动与健身",
            @"NSLocalNetworkUsageDescription": @"本地网络",
            @"NSUserTrackingUsageDescription": @"跨应用跟踪",
            @"NSHealthShareUsageDescription": @"健康数据（读取）",
            @"NSHealthUpdateUsageDescription": @"健康数据（写入）",
            @"NSHomeKitUsageDescription": @"家庭",
            @"NSAppleMusicUsageDescription": @"Apple Music",
            @"NSNearbyInteractionUsageDescription": @"邻近交互",
            @"NSSiriUsageDescription": @"Siri",
            @"NSVideoSubscriberAccountUsageDescription": @"视频订阅账户",
            @"NSFocusStatusUsageDescription": @"专注状态",
            @"NSLocationPushServiceUsageDescription": @"位置推送服务",
        };
    });
    NSString *title = map[key];
    if (title) return title;
    if ([key hasPrefix:@"NS"] && [key hasSuffix:@"UsageDescription"] && key.length > 18) {
        return [key substringWithRange:NSMakeRange(2, key.length - 18)];
    }
    return key;
}

@implementation FXPAppInfo

+ (instancetype)infoWithIPAPath:(NSString *)path error:(NSError **)error {
    NSFileManager *fm = NSFileManager.defaultManager;
    NSError *localError = nil;
    NSDictionary *attrs = [fm attributesOfItemAtPath:path error:&localError];
    if (!attrs) {
        if (error) *error = localError ?: FXPError(10, @"找不到 IPA 文件");
        return nil;
    }
    FXPZipArchive *archive = [[FXPZipArchive alloc] initWithPath:path error:&localError];
    if (!archive) {
        if (error) *error = localError;
        return nil;
    }
    NSString *appPrefix = nil;
    for (FXPZipEntry *e in archive.entries) {
        if (![e.path hasPrefix:@"Payload/"]) continue;
        NSString *rest = [e.path substringFromIndex:8];
        NSRange slash = [rest rangeOfString:@"/"];
        NSString *first = slash.location == NSNotFound ? rest : [rest substringToIndex:slash.location];
        if (first.length > 4 && [first.pathExtension.lowercaseString isEqualToString:@"app"]) {
            appPrefix = [NSString stringWithFormat:@"Payload/%@/", first];
            break;
        }
    }
    if (!appPrefix) {
        if (error) *error = FXPError(11, @"IPA 中找不到 Payload/*.app");
        return nil;
    }
    NSMutableDictionary<NSString *, FXPZipEntry *> *files = [NSMutableDictionary dictionary];
    for (FXPZipEntry *e in archive.entries) {
        if (![e.path hasPrefix:appPrefix]) continue;
        NSString *rel = [e.path substringFromIndex:appPrefix.length];
        if (rel.length) files[rel] = e;
    }
    FXPZipEntry *infoEntry = files[@"Info.plist"];
    if (!infoEntry) {
        if (error) *error = FXPError(12, @"安装包缺少 Info.plist");
        return nil;
    }
    NSData *infoData = [archive readEntry:infoEntry maxLength:4 * 1024 * 1024 error:&localError];
    if (!infoData) {
        if (error) *error = localError;
        return nil;
    }
    id plist = [NSPropertyListSerialization propertyListWithData:infoData options:0 format:NULL error:NULL];
    if (![plist isKindOfClass:[NSDictionary class]]) {
        if (error) *error = FXPError(12, @"Info.plist 无法解析");
        return nil;
    }
    NSDictionary *info = (NSDictionary *)plist;
    NSString *bundleID = info[@"CFBundleIdentifier"];
    NSString *executable = info[@"CFBundleExecutable"];
    if (![bundleID isKindOfClass:[NSString class]] || !bundleID.length) {
        if (error) *error = FXPError(12, @"Info.plist 缺少 CFBundleIdentifier");
        return nil;
    }
    if (![executable isKindOfClass:[NSString class]] || !executable.length) {
        if (error) *error = FXPError(12, @"Info.plist 缺少 CFBundleExecutable");
        return nil;
    }
    NSString *appDirName = [appPrefix substringWithRange:NSMakeRange(8, appPrefix.length - 9)];

    FXPAppInfo *result = [[FXPAppInfo alloc] init];
    result.ipaPath = path;
    result.appDirectory = appPrefix;
    result.ipaSize = [attrs[NSFileSize] unsignedLongLongValue];
    NSString *display = info[@"CFBundleDisplayName"];
    if (![display isKindOfClass:[NSString class]] || !display.length) display = info[@"CFBundleName"];
    if (![display isKindOfClass:[NSString class]] || !display.length) display = appDirName;
    result.displayName = display;
    result.bundleIdentifier = bundleID;
    NSString *version = info[@"CFBundleShortVersionString"];
    if (![version isKindOfClass:[NSString class]] || !version.length) version = info[@"CFBundleVersion"];
    if (![version isKindOfClass:[NSString class]]) version = @"未知";
    result.version = version;
    NSString *build = info[@"CFBundleVersion"];
    result.buildVersion = [build isKindOfClass:[NSString class]] ? build : @"";
    NSString *minimumOS = info[@"MinimumOSVersion"];
    result.minimumOS = [minimumOS isKindOfClass:[NSString class]] ? minimumOS : @"";
    result.executableName = executable;

    FXPZipEntry *exeEntry = files[executable];
    if (!exeEntry) {
        if (error) *error = FXPError(12, [NSString stringWithFormat:@"安装包缺少可执行文件 %@", executable]);
        return nil;
    }
    NSData *exeData = [archive readEntry:exeEntry maxLength:1024 * 1024 error:&localError];
    FXPMachOInfo *macho = FXPAnalyzeMachO(exeData);
    result.architectures = macho.architectures.length ? macho.architectures : @"未知";
    if (!result.minimumOS.length) result.minimumOS = macho.minimumOS ?: @"";
    result.hasCodeSignature = macho.hasSignature;
    result.encrypted = macho.encrypted;
    result.hasCodeResources = files[@"_CodeSignature/CodeResources"] != nil || files[@"_CodeSignature/CodeDirectory"] != nil;

    if (result.hasCodeSignature && result.hasCodeResources) {
        result.signatureSummary = @"已有签名 · 安装时由 AppSync 校验并按需重签";
    } else if (result.hasCodeSignature) {
        result.signatureSummary = @"含代码签名段但缺少 _CodeSignature · AppSync 自动修复";
    } else if (result.hasCodeResources) {
        result.signatureSummary = @"含资源签名 · AppSync 自动补全代码签名";
    } else {
        result.signatureSummary = @"未签名 · AppSync 自动 ad-hoc 签名后安装";
    }

    UIImage *icon = nil;
    for (NSString *candidate in FXPIconCandidateNames(info)) {
        FXPZipEntry *iconEntry = files[candidate];
        if (!iconEntry) continue;
        NSData *iconData = [archive readEntry:iconEntry maxLength:8 * 1024 * 1024 error:NULL];
        if (iconData.length) {
            icon = [UIImage imageWithData:iconData];
            if (icon) break;
        }
    }
    result.icon = icon ?: FXPMonogramIcon(display);

    NSMutableArray<NSDictionary<NSString *, NSString *> *> *permissions = [NSMutableArray array];
    NSArray<NSString *> *keys = [[info allKeys] sortedArrayUsingSelector:@selector(compare:)];
    for (NSString *key in keys) {
        if (![key isKindOfClass:[NSString class]] || ![key hasSuffix:@"UsageDescription"]) continue;
        id value = info[key];
        if (![value isKindOfClass:[NSString class]] || ![(NSString *)value length]) continue;
        [permissions addObject:@{
            @"title": FXPPermissionTitle(key),
            @"detail": (NSString *)value,
            @"key": key
        }];
    }
    id bgModes = info[@"UIBackgroundModes"];
    if ([bgModes isKindOfClass:[NSArray class]] && [(NSArray *)bgModes count]) {
        NSMutableArray<NSString *> *titles = [NSMutableArray array];
        for (id mode in (NSArray *)bgModes) {
            if (![mode isKindOfClass:[NSString class]]) continue;
            NSString *m = (NSString *)mode;
            if ([m isEqualToString:@"audio"]) [titles addObject:@"音频播放"];
            else if ([m isEqualToString:@"voip"]) [titles addObject:@"网络通话"];
            else if ([m isEqualToString:@"location"]) [titles addObject:@"后台定位"];
            else if ([m isEqualToString:@"fetch"]) [titles addObject:@"后台刷新"];
            else if ([m isEqualToString:@"remote-notification"]) [titles addObject:@"远程通知"];
            else if ([m isEqualToString:@"processing"]) [titles addObject:@"后台处理"];
            else [titles addObject:m];
        }
        if (titles.count) {
            [permissions addObject:@{
                @"title": @"后台运行模式",
                @"detail": [titles componentsJoinedByString:@"、"],
                @"key": @"UIBackgroundModes"
            }];
        }
    }
    result.permissions = permissions;
    return result;
}

@end

// ---------------------------------------------------------------------------
// MobileInstallation / LSApplicationWorkspace bridge
// ---------------------------------------------------------------------------

static Class FXPWorkspaceClass(void) {
    static Class cls;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        dlopen("/System/Library/Frameworks/CoreServices.framework/CoreServices", RTLD_NOW);
        cls = NSClassFromString(@"LSApplicationWorkspace");
    });
    return cls;
}

static id FXPDefaultWorkspace(void) {
    Class cls = FXPWorkspaceClass();
    if (!cls) return nil;
    SEL sel = NSSelectorFromString(@"defaultWorkspace");
    if (![(id)cls respondsToSelector:sel]) return nil;
    return ((id (*)(id, SEL))objc_msgSend)(cls, sel);
}

static id FXPProxyValue(id proxy, NSString *selectorName) {
    SEL sel = NSSelectorFromString(selectorName);
    if (!proxy || ![proxy respondsToSelector:sel]) return nil;
    return ((id (*)(id, SEL))objc_msgSend)(proxy, sel);
}

// iOS 26/27 install route 2: InstallCoordination / IXAppInstallCoordinator. Several public
// implementations try LSApplicationWorkspace usingBlock: first and fall back to this modern
// coordinator API (with MIInstallOptions) when LaunchServices refuses the install.
static NSString *FXPShortDomain(NSString *domain) {
    NSString *d = domain ?: @"?";
    if ([d hasSuffix:@"ErrorDomain"]) d = [d substringToIndex:d.length - 11];
    return d;
}

static NSString *FXPErrorChain(NSError *err, int depth) {
    if (!err || depth > 4) return @"";
    NSString *desc = err.localizedDescription ?: @"";
    NSString *reason = err.userInfo[NSLocalizedFailureReasonErrorKey];
    NSString *path = err.userInfo[NSFilePathErrorKey] ?: err.userInfo[@"NSFilePath"];
    NSMutableString *s = [NSMutableString stringWithFormat:@"%@%@#%ld:%@",
                          depth == 0 ? @"" : @"<-", FXPShortDomain(err.domain), (long)err.code, desc];
    if ([reason isKindOfClass:NSString.class] && reason.length &&
        ![desc containsString:reason] && s.length < 700) {
        [s appendFormat:@" (r:%@)", reason];
    }
    if ([path isKindOfClass:NSString.class] && path.length && s.length < 800) {
        [s appendFormat:@" [p:%@]", path.lastPathComponent ?: path];
    }
    NSError *under = err.userInfo[NSUnderlyingErrorKey];
    if ([under isKindOfClass:NSError.class] && s.length < 900) {
        [s appendString:FXPErrorChain(under, depth + 1)];
    }
    return s;
}

static NSString *FXPInstallDiagnostics(id options) {
    NSFileManager *fm = NSFileManager.defaultManager;
    BOOL bin = [fm fileExistsAtPath:@"/System/Library/PrivateFrameworks/InstallCoordination.framework/Support/installcoordinationd"];
    BOOL plist = [fm fileExistsAtPath:@"/System/Library/LaunchDaemons/com.apple.installcoordinationd.plist"];
    NSMutableString *out = [NSMutableString stringWithFormat:@"icd bin=%d plist=%d\n", bin, plist];

    // 1) Resolve the system group container used by IXGlobalConfiguration PromiseStaging.
    void *cm = dlopen("/usr/lib/system/libsystem_containermanager.dylib", RTLD_NOW | RTLD_LOCAL);
    if (!cm) cm = RTLD_DEFAULT;
    typedef char *(*fxp_group_path_fn)(CFStringRef);
    fxp_group_path_fn groupPath = (fxp_group_path_fn)dlsym(cm, "container_system_group_path_for_identifier");
    if (groupPath) {
        char *raw = groupPath((__bridge CFStringRef)@"systemgroup.com.apple.installcoordinationd");
        if (raw) {
            NSString *p = [NSString stringWithUTF8String:raw] ?: @"";
            BOOL dirEx = [fm fileExistsAtPath:p];
            NSString *shortP = [p stringByReplacingOccurrencesOfString:@"/private/var/containers/Shared/SystemGroup/" withString:@"SG/"];
            [out appendFormat:@"grp=%@ ex=%d\n", shortP, dirEx];
            free(raw);
        } else {
            [out appendString:@"grp=NULL\n"];
        }
    } else {
        [out appendString:@"grp=dlsym_fail\n"];
    }

    // 2) Probe raw XPC reachability of com.apple.installcoordinationd (2s timeout).
    void *xpc = dlopen("/usr/lib/system/libxpc.dylib", RTLD_NOW | RTLD_LOCAL);
    if (!xpc) xpc = RTLD_DEFAULT;
    typedef void *(*fxp_xpc_create_fn)(const char *, void *, uint64_t);
    typedef void (*fxp_xpc_set_handler_fn)(void *, void (^)(void *));
    typedef void (*fxp_xpc_resume_fn)(void *);
    typedef void (*fxp_xpc_send_reply_fn)(void *, void *, void *, void (^)(void *));
    typedef void *(*fxp_xpc_dict_create_fn)(const void *, const void *, size_t);
    typedef char *(*fxp_xpc_desc_fn)(void *);
    typedef void (*fxp_xpc_release_fn)(void *);
    fxp_xpc_create_fn createFn = (fxp_xpc_create_fn)dlsym(xpc, "xpc_connection_create_mach_service");
    fxp_xpc_set_handler_fn setH = (fxp_xpc_set_handler_fn)dlsym(xpc, "xpc_connection_set_event_handler");
    fxp_xpc_resume_fn resumeFn = (fxp_xpc_resume_fn)dlsym(xpc, "xpc_connection_resume");
    fxp_xpc_send_reply_fn sendReply = (fxp_xpc_send_reply_fn)dlsym(xpc, "xpc_connection_send_message_with_reply");
    fxp_xpc_dict_create_fn dictCreate = (fxp_xpc_dict_create_fn)dlsym(xpc, "xpc_dictionary_create");
    fxp_xpc_desc_fn descFn = (fxp_xpc_desc_fn)dlsym(xpc, "xpc_copy_description");
    fxp_xpc_release_fn relFn = (fxp_xpc_release_fn)dlsym(xpc, "xpc_release");
    if (createFn && setH && resumeFn && sendReply && dictCreate && descFn && relFn) {
        void *conn = createFn("com.apple.installcoordinationd", NULL, 0);
        if (conn) {
            setH(conn, ^(void *ev) { (void)ev; });
            resumeFn(conn);
            void *msg = dictCreate(NULL, NULL, 0);
            __block NSString *xpcDesc = nil;
            dispatch_semaphore_t sem = dispatch_semaphore_create(0);
            sendReply(conn, msg, (__bridge void *)dispatch_get_global_queue(QOS_CLASS_DEFAULT, 0), ^(void *reply) {
                if (reply) {
                    char *d = descFn(reply);
                    if (d) { xpcDesc = [NSString stringWithUTF8String:d]; free(d); }
                }
                dispatch_semaphore_signal(sem);
            });
            long waited = dispatch_semaphore_wait(sem, dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2.0 * NSEC_PER_SEC)));
            NSString *summary = xpcDesc ?: (waited == 0 ? @"no-desc" : @"timeout(2s)");
            if (summary.length > 130) summary = [summary substringToIndex:130];
            [out appendFormat:@"xpc=%@\n", summary];
            relFn(msg);
            relFn(conn);
        } else {
            [out appendString:@"xpc=create_null\n"];
        }
    } else {
        [out appendString:@"xpc=syms_missing\n"];
    }

    NSString *optDesc = [options description] ?: @"";
    optDesc = [optDesc stringByReplacingOccurrencesOfString:@"\n" withString:@" "];
    if (optDesc.length > 190) optDesc = [optDesc substringToIndex:190];
    [out appendFormat:@"opts=%@", optDesc];
    return out;
}

static NSString *FXPClip(NSString *s, NSUInteger maxLen) {
    NSString *t = s ?: @"";
    return t.length > maxLen ? [t substringToIndex:maxLen] : t;
}

static id FXPBuildCoordinatorOptions(NSString *bundleID, NSError **error) {
    dlopen("/System/Library/PrivateFrameworks/MobileInstallation.framework/MobileInstallation", RTLD_NOW);
    dlopen("/System/Library/PrivateFrameworks/InstallCoordination.framework/InstallCoordination", RTLD_NOW);
    Class optionsClass = NSClassFromString(@"MIInstallOptions");
    if (!optionsClass) {
        if (error) *error = FXPError(23, @"当前系统缺少 MIInstallOptions 类");
        return nil;
    }
    id options = [[optionsClass alloc] init];
    @try {
        [options setValue:@1 forKey:@"installTargetType"];
        [options setValue:@1 forKey:@"lsInstallType"];
        [options setValue:@NO forKey:@"allowLocalProvisioned"];
        [options setValue:@NO forKey:@"developerInstall"];
        [options setValue:@YES forKey:@"userInitiated"];
        [options setValue:bundleID forKey:@"bundleIdentifier"];
    } @catch (NSException *exception) {
        if (error) {
            *error = FXPError(23, [NSString stringWithFormat:@"无法构造 MIInstallOptions：%@",
                                   exception.reason ?: @"unknown"]);
        }
        return nil;
    }
    return options;
}

// Build MIInstallOptions for direct installd MobileInstallationInstallApp.
static id FXPBuildDirectMIInstallOptions(NSString *bundleID) {
    Class optionsClass = NSClassFromString(@"MIInstallOptions");
    if (!optionsClass) return nil;
    id options = [[optionsClass alloc] init];
    @try {
        [options setValue:@1 forKey:@"installTargetType"];
        [options setValue:@1 forKey:@"lsInstallType"];
        [options setValue:@NO forKey:@"allowLocalProvisioned"];
        [options setValue:@NO forKey:@"developerInstall"];
        [options setValue:@YES forKey:@"userInitiated"];
        [options setValue:bundleID forKey:@"bundleIdentifier"];
    } @catch (NSException *exception) {
        (void)exception;
        return nil;
    }
    return options;
}

// Route C: talk directly to installd (com.apple.mobile.installd) via MobileInstallation's
// synchronous C API MobileInstallationInstallApp. installd's MobileInstallationServiceDelegate
// accepts every connection (return YES) and checks allowedSPI inside installURL: for
// "InstallForInstallCoordination". installd runs as _installd, so the input IPA and its parent
// directory (where installd places <parent>/extracted) are staged under /private/var/tmp with
// world-traversable permissions (0777 dir / 0644 ipa), outside our app container (0700 root).
// AppSync hooks MICodeSigningVerifier inside installd to repair/ad-hoc sign user bundles.
static BOOL FXPInstallDirectViaInstalld(NSString *ipaPath, NSString *bundleID, NSError **error) {
    void *miLib = dlopen("/System/Library/PrivateFrameworks/MobileInstallation.framework/MobileInstallation", RTLD_NOW | RTLD_GLOBAL);
    if (!miLib) miLib = RTLD_DEFAULT;
    typedef BOOL (*fxp_mi_install_app_fn)(NSURL *, id, NSUInteger, id, dispatch_queue_t,
                                          id *, id *, NSError **, id, id);
    fxp_mi_install_app_fn installApp = (fxp_mi_install_app_fn)dlsym(miLib, "MobileInstallationInstallApp");
    if (!installApp) installApp = (fxp_mi_install_app_fn)dlsym(RTLD_DEFAULT, "MobileInstallationInstallApp");
    if (!installApp) {
        if (error) *error = FXPError(24, @"找不到 MobileInstallationInstallApp 符号");
        return NO;
    }
    id miOptions = FXPBuildDirectMIInstallOptions(bundleID);
    if (!miOptions) {
        if (error) *error = FXPError(24, @"无法构造 installd 直连 MIInstallOptions");
        return NO;
    }
    NSUInteger domain = 1;
    typedef BOOL (*fxp_valid_domain_fn)(NSUInteger);
    fxp_valid_domain_fn validDomain = (fxp_valid_domain_fn)dlsym(miLib, "MIIsValidInstallationDomain");
    if (!validDomain) validDomain = (fxp_valid_domain_fn)dlsym(RTLD_DEFAULT, "MIIsValidInstallationDomain");
    if (validDomain) {
        const NSUInteger candidates[] = {1, 2, 0, 3};
        BOOL found = NO;
        for (unsigned i = 0; i < 4; ++i) {
            if (validDomain(candidates[i])) { domain = candidates[i]; found = YES; break; }
        }
        if (!found) {
            if (error) *error = FXPError(24, @"MIIsValidInstallationDomain 拒绝了所有候选 domain");
            return NO;
        }
    }

    NSString *dir = [@"/private/var/tmp" stringByAppendingPathComponent:
                     [@"fuxi-mi-" stringByAppendingString:NSUUID.UUID.UUIDString]];
    if (mkdir(dir.fileSystemRepresentation, 0777) != 0 && errno != EEXIST) {
        if (error) *error = FXPError(24, [NSString stringWithFormat:@"无法创建 /private/var/tmp 暂存目录: errno=%d", errno]);
        return NO;
    }
    chmod(dir.fileSystemRepresentation, 0777);
    NSString *copy = [dir stringByAppendingPathComponent:@"install.ipa"];
    NSError *cpErr = nil;
    NSFileManager *fm = NSFileManager.defaultManager;
    if (![fm copyItemAtPath:ipaPath toPath:copy error:&cpErr]) {
        chmod(dir.fileSystemRepresentation, 0755);
        if (error) *error = cpErr ?: FXPError(24, @"复制 IPA 到公共暂存目录失败");
        return NO;
    }
    chmod(copy.fileSystemRepresentation, 0644);

    NSError *miError = nil;
    id recordOut = nil;
    BOOL ok = NO;
    @try {
        NSURL *url = [NSURL fileURLWithPath:copy isDirectory:NO];
        ok = installApp(url, nil, domain, miOptions, NULL, NULL, &recordOut, &miError, NULL, NULL);
    } @catch (NSException *exception) {
        ok = NO;
        miError = FXPError(24, [NSString stringWithFormat:@"MobileInstallationInstallApp 异常: %@",
                                exception.reason ?: @"unknown"]);
    }
    (void)recordOut;
    [fm removeItemAtPath:dir error:nil];
    if (!ok) {
        if (error) *error = miError ?: FXPError(24, [NSString stringWithFormat:@"installd 直连返回 NO (domain=%lu)", (unsigned long)domain]);
        return NO;
    }
    return YES;
}

static BOOL FXPUninstallDirectViaInstalld(NSString *bundleID, NSError **error) {
    void *miLib = dlopen("/System/Library/PrivateFrameworks/MobileInstallation.framework/MobileInstallation", RTLD_NOW | RTLD_GLOBAL);
    if (!miLib) miLib = RTLD_DEFAULT;
    typedef BOOL (*fxp_mi_uninstall_fn)(id, id, NSError **);
    fxp_mi_uninstall_fn uninstallFn = (fxp_mi_uninstall_fn)dlsym(miLib, "MobileInstallationUninstallAppWithIdentity");
    if (!uninstallFn) uninstallFn = (fxp_mi_uninstall_fn)dlsym(RTLD_DEFAULT, "MobileInstallationUninstallAppWithIdentity");
    Class identCls = NSClassFromString(@"MIAppIdentity");
    if (!uninstallFn || !identCls) {
        if (error) *error = FXPError(22, @"缺少 MobileInstallationUninstallAppWithIdentity 或 MIAppIdentity");
        return NO;
    }
    SEL initSel = NSSelectorFromString(@"initWithBundleID:");
    id identity = ((id (*)(id, SEL, NSString *))objc_msgSend)([identCls alloc], initSel, bundleID);
    if (!identity) {
        if (error) *error = FXPError(22, @"无法构造 MIAppIdentity");
        return NO;
    }
    NSError *unErr = nil;
    BOOL ok = uninstallFn(identity, nil, &unErr);
    if (!ok && error) *error = unErr ?: FXPError(22, @"installd 直连卸载返回 NO");
    return ok;
}

static BOOL FXPCallCoordinator(id coordinator, NSURL *sourceURL, id options, BOOL consumeSource,
                               NSError **error) {
    SEL consumeSelector = NSSelectorFromString(@"installApplication:consumeSource:options:completion:");
    SEL simpleSelector = NSSelectorFromString(@"installApplication:options:completion:");
    SEL selector = nil;
    BOOL withConsume = NO;
    if ([coordinator respondsToSelector:consumeSelector]) {
        selector = consumeSelector;
        withConsume = YES;
    } else if ([coordinator respondsToSelector:simpleSelector]) {
        selector = simpleSelector;
    }
    if (!selector) {
        if (error) *error = FXPError(23, @"当前系统缺少 IXAppInstallCoordinator 安装接口");
        return NO;
    }
    dispatch_semaphore_t semaphore = dispatch_semaphore_create(0);
    __block NSError *installError = nil;
    void (^completion)(id, NSError *) = ^(id identity, NSError *completionError) {
        (void)identity;
        installError = completionError;
        dispatch_semaphore_signal(semaphore);
    };
    @try {
        if (withConsume) {
            ((void (*)(id, SEL, NSURL *, BOOL, id, void (^)(id, NSError *)))objc_msgSend)(
                coordinator, selector, sourceURL, consumeSource, options, completion);
        } else {
            ((void (*)(id, SEL, NSURL *, id, void (^)(id, NSError *)))objc_msgSend)(
                coordinator, selector, sourceURL, options, completion);
        }
    } @catch (NSException *exception) {
        if (error) {
            *error = FXPError(23, [NSString stringWithFormat:@"调用安装协调器异常：%@",
                                   exception.reason ?: @"unknown"]);
        }
        return NO;
    }
    if (dispatch_semaphore_wait(semaphore, dispatch_time(DISPATCH_TIME_NOW, 120 * NSEC_PER_SEC)) != 0) {
        if (error) *error = FXPError(23, @"系统安装协调器超时");
        return NO;
    }
    if (installError != nil) {
        if (error) *error = installError;
        return NO;
    }
    return YES;
}

// Extract a full IPA into destRoot (standard <destRoot>/Payload/<App>.app layout) and return
// the first .app bundle directory path. Reuses FXPZipArchive's central-directory/zlib reader.
static NSString *FXPExtractIPADirectory(NSString *ipaPath, NSString *destRoot, NSError **error) {
    NSError *localError = nil;
    FXPZipArchive *zip = [[FXPZipArchive alloc] initWithPath:ipaPath error:&localError];
    if (!zip) {
        if (error) *error = localError ?: FXPError(20, @"无法解析 IPA 目录结构");
        return nil;
    }
    NSFileManager *fm = NSFileManager.defaultManager;
    NSDictionary *dirAttrs = @{NSFilePosixPermissions: @0755};
    if (![fm createDirectoryAtPath:destRoot withIntermediateDirectories:YES
                        attributes:dirAttrs error:&localError]) {
        if (error) *error = localError ?: FXPError(20, @"无法创建 IPA 解压目录");
        return nil;
    }
    NSUInteger rootLen = destRoot.length;
    for (FXPZipEntry *entry in zip.entries) {
        NSString *rel = entry.path;
        if (!rel.length || [rel hasPrefix:@"/"] ||
            [[rel componentsSeparatedByString:@"/"] containsObject:@".."]) {
            continue;
        }
        NSString *dst = [destRoot stringByAppendingPathComponent:rel];
        if (dst.length <= rootLen) continue;
        if ([rel hasSuffix:@"/"]) {
            [fm createDirectoryAtPath:dst withIntermediateDirectories:YES
                           attributes:dirAttrs error:nil];
            continue;
        }
        NSString *parent = [dst stringByDeletingLastPathComponent];
        if (![fm createDirectoryAtPath:parent withIntermediateDirectories:YES
                            attributes:dirAttrs error:&localError]) {
            if (error) *error = localError ?: FXPError(20, @"无法创建解压子目录");
            return nil;
        }
        if (entry.uncompressedSize > 512ULL * 1024 * 1024) {
            if (error) *error = FXPError(20, @"IPA 内单个文件超过 512MB 限制");
            return nil;
        }
        NSData *data = [zip readEntry:entry maxLength:(NSUInteger)(entry.uncompressedSize + 16)
                                error:&localError];
        if (!data) {
            if (error) *error = localError ?: FXPError(20, @"解压 IPA 文件条目失败");
            return nil;
        }
        int mode = 0644;
        if (data.length >= 4) {
            const uint8_t *b = data.bytes;
            uint32_t magic = ((uint32_t)b[0] << 24) | ((uint32_t)b[1] << 16) |
                             ((uint32_t)b[2] << 8) | (uint32_t)b[3];
            if (magic == 0xfeedfacfu || magic == 0xfeedfaceu || magic == 0xcafebabeu) {
                mode = 0755;
            }
        }
        if (![data writeToFile:dst options:NSDataWritingAtomic error:&localError]) {
            if (error) *error = localError ?: FXPError(20, @"写入解压文件失败");
            return nil;
        }
        [fm setAttributes:@{NSFilePosixPermissions: @(mode)} ofItemAtPath:dst error:nil];
    }
    NSString *payload = [destRoot stringByAppendingPathComponent:@"Payload"];
    NSArray<NSString *> *items = [fm contentsOfDirectoryAtPath:payload error:&localError];
    for (NSString *name in items ?: @[]) {
        if (![name hasSuffix:@".app"]) continue;
        NSString *candidate = [payload stringByAppendingPathComponent:name];
        BOOL isDir = NO;
        if ([fm fileExistsAtPath:candidate isDirectory:&isDir] && isDir) {
            return candidate;
        }
    }
    if (error) *error = localError ?: FXPError(11, @"解压后未找到 Payload/*.app");
    return nil;
}

// iOS 26/27 InstallCoordination route. Order matches Sevenfold's iOS 26+ flow:
// route A passes the extracted .app bundle directory URL (skips IX's temporary IPA staging
// extraction and sets promise shouldCopy when consumeSource=NO); route B falls back to the
// .ipa file URL. On failure returns both underlying error chains plus environment diagnostics.
static BOOL FXPInstallViaCoordinator(NSURL *packageURL, NSString *bundleID, NSError **error, NSString **diagOut) {
    dlopen("/System/Library/PrivateFrameworks/MobileInstallation.framework/MobileInstallation", RTLD_NOW);
    dlopen("/System/Library/PrivateFrameworks/InstallCoordination.framework/InstallCoordination", RTLD_NOW);
    Class coordinator = NSClassFromString(@"IXAppInstallCoordinator");
    NSError *optionsError = nil;
    id options = FXPBuildCoordinatorOptions(bundleID, &optionsError);
    if (!options || !coordinator) {
        if (error) *error = optionsError ?: FXPError(23, @"当前系统缺少 IXAppInstallCoordinator 类");
        return NO;
    }

    NSString *extractRoot = [[packageURL.path stringByDeletingLastPathComponent]
                             stringByAppendingPathComponent:@"extracted"];
    NSError *dirError = nil;
    NSString *appDir = FXPExtractIPADirectory(packageURL.path, extractRoot, &dirError);
    if (appDir) {
        NSURL *appDirURL = [NSURL fileURLWithPath:appDir isDirectory:YES];
        if (FXPCallCoordinator(coordinator, appDirURL, options, NO, &dirError)) {
            return YES;
        }
    }

    NSError *ipaError = nil;
    if (FXPCallCoordinator(coordinator, packageURL, options, YES, &ipaError)) {
        return YES;
    }

    if (error) *error = ipaError ?: dirError;
    if (diagOut) {
        NSString *dirChain = dirError ? FXPErrorChain(dirError, 0) : @"未知目录路线错误";
        NSString *ipaChain = ipaError ? FXPErrorChain(ipaError, 0) : @"未知IPA路线错误";
        *diagOut = [NSString stringWithFormat:@"dir:%@\nipa:%@\n%@",
                    FXPClip(dirChain, 230), FXPClip(ipaChain, 230),
                    FXPClip(FXPInstallDiagnostics(options), 210)];
    }
    return NO;
}

static BOOL FXPInstallIPA(NSString *ipaPath, NSString *bundleID, NSError **error) {
    NSFileManager *fm = NSFileManager.defaultManager;
    if (!bundleID.length) {
        if (error) *error = FXPError(20, @"安装包缺少 CFBundleIdentifier");
        return NO;
    }
    NSString *directory = [NSTemporaryDirectory() stringByAppendingPathComponent:
                           [@"fuxi-install-" stringByAppendingString:NSUUID.UUID.UUIDString]];
    NSError *localError = nil;
    if (![fm createDirectoryAtPath:directory withIntermediateDirectories:NO
                        attributes:@{NSFilePosixPermissions: @0755} error:&localError]) {
        if (error) *error = localError ?: FXPError(20, @"无法创建临时安装目录");
        return NO;
    }
    NSString *copy = [directory stringByAppendingPathComponent:@"install.ipa"];
    BOOL installed = NO;
    NSError *copyError = nil;
    if ([fm copyItemAtPath:ipaPath toPath:copy error:&copyError]) {
        id workspace = FXPDefaultWorkspace();
        NSURL *packageURL = [NSURL fileURLWithPath:copy];
        // LSApplicationWorkspace install APIs on iOS 26+ are stubs returning OSStatus -4;
        // kept only for older iOS compatibility before falling through to coordinator.
        NSDictionary *options = @{@"CFBundleIdentifier": bundleID,
                                  @"AllowInstallLocalProvisioned": @YES};
        SEL blockSelector = NSSelectorFromString(@"installApplication:withOptions:error:usingBlock:");
        SEL legacySelector = NSSelectorFromString(@"installApplication:withOptions:error:");
        NSError *workspaceError = nil;
        NSError *directError = nil;
        if (workspace && [workspace respondsToSelector:blockSelector]) {
            NSError *installError = nil;
            void (^progress)(NSDictionary *) = ^(NSDictionary *step) { (void)step; };
            installed = ((BOOL (*)(id, SEL, NSURL *, NSDictionary *, NSError **,
                                   void (^)(NSDictionary *)))objc_msgSend)(
                workspace, blockSelector, packageURL, options, &installError, progress);
            if (!installed) workspaceError = installError ?: FXPError(21, @"系统安装服务返回失败");
        } else if (workspace && [workspace respondsToSelector:legacySelector]) {
            NSError *installError = nil;
            installed = ((BOOL (*)(id, SEL, NSURL *, NSDictionary *, NSError **))objc_msgSend)(
                workspace, legacySelector, packageURL, options, &installError);
            if (!installed) workspaceError = installError ?: FXPError(21, @"系统安装服务返回失败");
        } else {
            workspaceError = FXPError(21, @"当前系统缺少 LSApplicationWorkspace 安装接口");
        }
        if (!installed) {
            // Route C first: direct installd via MobileInstallationInstallApp (no installcoordinationd
            // dependency). If it fails, fall back to IXAppInstallCoordinator (.app dir then .ipa).
            installed = FXPInstallDirectViaInstalld(copy, bundleID, &directError);
            if (installed) {
                NSLog(@"[FuxiInstaller] installed via direct installd route");
            }
        }
        if (!installed) {
            NSError *coordinatorError = nil;
            NSString *diag = nil;
            installed = FXPInstallViaCoordinator(packageURL, bundleID, &coordinatorError, &diag);
            if (!installed && error) {
                NSString *miChain = directError ? FXPErrorChain(directError, 0) : @"direct route skipped";
                NSString *msg = diag.length
                    ? [NSString stringWithFormat:@"mi:%@\n%@", FXPClip(miChain, 420), diag]
                    : [NSString stringWithFormat:@"mi:%@\n[IX] %@", FXPClip(miChain, 420), (coordinatorError ?: workspaceError).localizedDescription ?: @"安装失败"];
                NSInteger code = directError ? directError.code : (coordinatorError ? coordinatorError.code : 24);
                *error = [NSError errorWithDomain:FXPErrorDomain code:code
                                         userInfo:@{NSLocalizedDescriptionKey: msg}];
            }
        }
    } else if (error) {
        *error = copyError ?: FXPError(20, @"无法复制安装包到临时目录");
    }
    [fm removeItemAtPath:directory error:NULL];
    return installed;
}


static BOOL FXPOpenApplication(NSString *bundleID) {
    id workspace = FXPDefaultWorkspace();
    if (!workspace || !bundleID.length) return NO;
    SEL sel = NSSelectorFromString(@"openApplicationWithBundleID:");
    if (![workspace respondsToSelector:sel]) return NO;
    return ((BOOL (*)(id, SEL, NSString *))objc_msgSend)(workspace, sel, bundleID);
}

static BOOL FXPUninstallApplication(NSString *bundleID, NSError **error) {
    if (!bundleID.length) {
        if (error) *error = FXPError(22, @"缺少 bundleID");
        return NO;
    }
    // Try direct installd uninstall first (checks UninstallForInstallCoordination SPI in allowedSPI).
    NSError *directUnErr = nil;
    if (FXPUninstallDirectViaInstalld(bundleID, &directUnErr)) return YES;
    // LSApplicationWorkspace uninstall entry points are also -4 stubs on iOS 26+;
    // use IXAppInstallCoordinator non-interactive uninstall there first.
    dlopen("/System/Library/PrivateFrameworks/MobileInstallation.framework/MobileInstallation", RTLD_NOW);
    dlopen("/System/Library/PrivateFrameworks/InstallCoordination.framework/InstallCoordination", RTLD_NOW);
    Class coordinator = NSClassFromString(@"IXAppInstallCoordinator");
    if (coordinator) {
        SEL fullSel = NSSelectorFromString(
            @"uninstallAppWithBundleID:requestUserConfirmation:waitForDeletion:error:");
        SEL simpleSel = NSSelectorFromString(@"uninstallAppWithBundleID:error:");
        NSError *localError = nil;
        BOOL ok = NO;
        if ([coordinator respondsToSelector:fullSel]) {
            ok = ((BOOL (*)(id, SEL, NSString *, BOOL, BOOL, NSError **))objc_msgSend)(
                coordinator, fullSel, bundleID, NO, YES, &localError);
        } else if ([coordinator respondsToSelector:simpleSel]) {
            ok = ((BOOL (*)(id, SEL, NSString *, NSError **))objc_msgSend)(
                coordinator, simpleSel, bundleID, &localError);
        } else {
            localError = FXPError(22, @"当前系统缺少 coordinator 卸载接口");
        }
        if (!ok && error) {
            NSString *msg = localError ? FXPErrorChain(localError, 0) : @"卸载失败";
            *error = [NSError errorWithDomain:FXPErrorDomain code:(localError ? localError.code : 22)
                                     userInfo:@{NSLocalizedDescriptionKey:
                                                    [NSString stringWithFormat:@"[IX-un] %@", FXPClip(msg, 600)]}];
        }
        return ok;
    }
    id workspace = FXPDefaultWorkspace();
    if (!workspace || !bundleID.length) return NO;
    NSError *localError = nil;
    BOOL ok = NO;
    SEL blockSelector = NSSelectorFromString(@"uninstallApplication:withOptions:error:usingBlock:");
    SEL legacySelector = NSSelectorFromString(@"uninstallApplication:withOptions:error:");
    if ([workspace respondsToSelector:blockSelector]) {
        ok = ((BOOL (*)(id, SEL, NSString *, NSDictionary *, NSError **, id))objc_msgSend)(
            workspace, blockSelector, bundleID, @{@"ApplicationType": @"User"}, &localError, nil);
    } else if ([workspace respondsToSelector:legacySelector]) {
        ok = ((BOOL (*)(id, SEL, NSString *, NSDictionary *, NSError **))objc_msgSend)(
            workspace, legacySelector, bundleID, @{@"ApplicationType": @"User"}, &localError);
    } else {
        if (error) *error = FXPError(22, @"当前系统不支持通过该接口卸载应用");
        return NO;
    }
    if (!ok && error) *error = localError ?: FXPError(22, @"卸载失败");
    return ok;
}

@class FXPInstalledApp;
static NSArray<FXPInstalledApp *> *FXPListInstalledApps(void);

@interface FXPInstalledApp : NSObject
@property (nonatomic, copy) NSString *name;
@property (nonatomic, copy) NSString *bundleID;
@property (nonatomic, copy) NSString *version;
@property (nonatomic, copy) NSString *bundlePath;
@property (nonatomic, strong) UIImage *icon;
@end

@implementation FXPInstalledApp
@end

static FXPInstalledApp *FXPInstalledAppFromBundle(NSString *bundlePath, NSString *fallbackName,
                                                  NSString *fallbackVersion) {
    NSDictionary *info = FXPReadPlistFile([bundlePath stringByAppendingPathComponent:@"Info.plist"]);
    NSString *bid = info[@"CFBundleIdentifier"];
    if (![bid isKindOfClass:[NSString class]] || !bid.length) return nil;
    FXPInstalledApp *app = [[FXPInstalledApp alloc] init];
    app.bundleID = bid;
    app.bundlePath = bundlePath;
    NSString *name = info[@"CFBundleDisplayName"];
    if (![name isKindOfClass:[NSString class]] || !name.length) name = info[@"CFBundleName"];
    if (![name isKindOfClass:[NSString class]] || !name.length) name = fallbackName;
    if (![name isKindOfClass:[NSString class]] || !name.length) name = bid;
    app.name = name;
    NSString *ver = info[@"CFBundleShortVersionString"];
    if (![ver isKindOfClass:[NSString class]] || !ver.length) ver = info[@"CFBundleVersion"];
    if (![ver isKindOfClass:[NSString class]] || !ver.length) ver = fallbackVersion;
    app.version = [ver isKindOfClass:[NSString class]] ? ver : @"";
    app.icon = FXPLoadBundleIcon(bundlePath, info) ?: FXPMonogramIcon(app.name);
    return app;
}

static NSArray<FXPInstalledApp *> *FXPListInstalledApps(void) {
    NSMutableArray<FXPInstalledApp *> *out = [NSMutableArray array];
    NSMutableSet<NSString *> *seen = [NSMutableSet set];
    id workspace = FXPDefaultWorkspace();
    NSArray *proxies = nil;
    for (NSString *selectorName in @[@"allApplications", @"allInstalledApplications"]) {
        id value = FXPProxyValue(workspace, selectorName);
        if ([value isKindOfClass:[NSArray class]]) { proxies = (NSArray *)value; break; }
    }
    if (proxies) {
        for (id proxy in proxies) {
            id bidValue = FXPProxyValue(proxy, @"bundleIdentifier");
            if (![bidValue isKindOfClass:[NSString class]] || ![(NSString *)bidValue length]) continue;
            NSString *bid = (NSString *)bidValue;
            if ([seen containsObject:bid]) continue;
            id urlValue = FXPProxyValue(proxy, @"bundleURL");
            NSString *bundlePath = [urlValue isKindOfClass:[NSURL class]] ? ((NSURL *)urlValue).path : nil;
            if (!bundlePath.length) continue;
            id appType = FXPProxyValue(proxy, @"applicationType");
            if (appType) {
                NSString *typeString = [appType isKindOfClass:[NSString class]] ? (NSString *)appType : [appType description];
                if (![typeString isEqualToString:@"User"]) continue;
            } else if (![bundlePath containsString:@"/containers/Bundle/Application/"]) {
                continue;
            }
            id nameValue = FXPProxyValue(proxy, @"localizedName");
            id versionValue = FXPProxyValue(proxy, @"shortVersionString");
            FXPInstalledApp *app = FXPInstalledAppFromBundle(bundlePath,
                                                             [nameValue isKindOfClass:[NSString class]] ? nameValue : nil,
                                                             [versionValue isKindOfClass:[NSString class]] ? versionValue : nil);
            if (!app) continue;
            [out addObject:app];
            [seen addObject:bid];
        }
    }
    if (out.count == 0) {
        NSFileManager *fm = NSFileManager.defaultManager;
        NSArray<NSString *> *roots = @[@"/private/var/containers/Bundle/Application", @"/Applications"];
        for (NSString *root in roots) {
            BOOL nested = [root hasSuffix:@"/Application"];
            NSArray<NSString *> *entries = [fm contentsOfDirectoryAtPath:root error:NULL];
            for (NSString *entry in entries) {
                NSString *candidate = [root stringByAppendingPathComponent:entry];
                if (nested) {
                    NSArray<NSString *> *items = [fm contentsOfDirectoryAtPath:candidate error:NULL];
                    for (NSString *item in items) {
                        if (![item.pathExtension.lowercaseString isEqualToString:@"app"]) continue;
                        NSString *bundlePath = [candidate stringByAppendingPathComponent:item];
                        FXPInstalledApp *app = FXPInstalledAppFromBundle(bundlePath, [item stringByDeletingPathExtension], nil);
                        if (app && ![seen containsObject:app.bundleID]) { [out addObject:app]; [seen addObject:app.bundleID]; }
                    }
                } else if ([entry.pathExtension.lowercaseString isEqualToString:@"app"]) {
                    FXPInstalledApp *app = FXPInstalledAppFromBundle(candidate, [entry stringByDeletingPathExtension], nil);
                    if (app && ![seen containsObject:app.bundleID]) { [out addObject:app]; [seen addObject:app.bundleID]; }
                }
            }
        }
    }
    [out sortUsingComparator:^NSComparisonResult(FXPInstalledApp *a, FXPInstalledApp *b) {
        return [a.name localizedStandardCompare:b.name];
    }];
    return out;
}

// ---------------------------------------------------------------------------
// Small UIKit helpers
// ---------------------------------------------------------------------------

@interface FXPButtonCell : UITableViewCell
@property (nonatomic, strong) UIButton *button;
- (void)configureWithTitle:(NSString *)title style:(UIButtonConfiguration *)configuration enabled:(BOOL)enabled;
@end

@implementation FXPButtonCell

- (instancetype)initWithStyle:(UITableViewCellStyle)style reuseIdentifier:(NSString *)reuseIdentifier {
    self = [super initWithStyle:style reuseIdentifier:reuseIdentifier];
    if (self) {
        self.selectionStyle = UITableViewCellSelectionStyleNone;
        self.backgroundColor = [UIColor clearColor];
        _button = [UIButton buttonWithType:UIButtonTypeSystem];
        _button.translatesAutoresizingMaskIntoConstraints = NO;
        [self.contentView addSubview:_button];
        [NSLayoutConstraint activateConstraints:@[
            [_button.leadingAnchor constraintEqualToAnchor:self.contentView.layoutMarginsGuide.leadingAnchor],
            [_button.trailingAnchor constraintEqualToAnchor:self.contentView.layoutMarginsGuide.trailingAnchor],
            [_button.topAnchor constraintEqualToAnchor:self.contentView.topAnchor constant:8.0],
            [_button.bottomAnchor constraintEqualToAnchor:self.contentView.bottomAnchor constant:-8.0],
            [_button.heightAnchor constraintEqualToConstant:50.0],
        ]];
    }
    return self;
}

- (void)configureWithTitle:(NSString *)title style:(UIButtonConfiguration *)configuration enabled:(BOOL)enabled {
    configuration.title = title;
    _button.configuration = configuration;
    _button.enabled = enabled;
}

@end

@interface FXPBusyView : UIView
@property (nonatomic, strong) UIActivityIndicatorView *spinner;
@property (nonatomic, strong) UILabel *label;
- (instancetype)initWithMessage:(NSString *)message;
- (void)setMessage:(NSString *)message;
@end

@implementation FXPBusyView

- (instancetype)initWithMessage:(NSString *)message {
    self = [super initWithFrame:CGRectZero];
    if (self) {
        self.translatesAutoresizingMaskIntoConstraints = NO;
        self.userInteractionEnabled = YES;
        UIVisualEffectView *blur = [[UIVisualEffectView alloc] initWithEffect:[UIBlurEffect effectWithStyle:UIBlurEffectStyleSystemMaterial]];
        blur.translatesAutoresizingMaskIntoConstraints = NO;
        blur.layer.cornerRadius = 18.0;
        blur.layer.masksToBounds = YES;
        [self addSubview:blur];
        [NSLayoutConstraint activateConstraints:@[
            [blur.leadingAnchor constraintEqualToAnchor:self.leadingAnchor],
            [blur.trailingAnchor constraintEqualToAnchor:self.trailingAnchor],
            [blur.topAnchor constraintEqualToAnchor:self.topAnchor],
            [blur.bottomAnchor constraintEqualToAnchor:self.bottomAnchor],
        ]];
        _spinner = [[UIActivityIndicatorView alloc] initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleLarge];
        _spinner.translatesAutoresizingMaskIntoConstraints = NO;
        _spinner.color = [UIColor labelColor];
        _label = [[UILabel alloc] init];
        _label.translatesAutoresizingMaskIntoConstraints = NO;
        _label.textAlignment = NSTextAlignmentCenter;
        _label.numberOfLines = 0;
        _label.font = [UIFont preferredFontForTextStyle:UIFontTextStyleSubheadline];
        _label.textColor = [UIColor labelColor];
        _label.text = message;
        [blur.contentView addSubview:_spinner];
        [blur.contentView addSubview:_label];
        [NSLayoutConstraint activateConstraints:@[
            [_spinner.topAnchor constraintEqualToAnchor:blur.contentView.topAnchor constant:24.0],
            [_spinner.centerXAnchor constraintEqualToAnchor:blur.contentView.centerXAnchor],
            [_label.topAnchor constraintEqualToAnchor:_spinner.bottomAnchor constant:12.0],
            [_label.leadingAnchor constraintEqualToAnchor:blur.contentView.leadingAnchor constant:24.0],
            [_label.trailingAnchor constraintEqualToAnchor:blur.contentView.trailingAnchor constant:-24.0],
            [_label.bottomAnchor constraintEqualToAnchor:blur.contentView.bottomAnchor constant:-24.0],
            [blur.widthAnchor constraintGreaterThanOrEqualToConstant:160.0],
            [blur.widthAnchor constraintLessThanOrEqualToConstant:320.0],
        ]];
        [_spinner startAnimating];
        [self.widthAnchor constraintEqualToConstant:220.0].active = YES;
    }
    return self;
}

- (void)setMessage:(NSString *)message {
    self.label.text = message;
}

@end

static UIButtonConfiguration *FXPButtonConfig(BOOL filled, UIColor *color) {
    UIButtonConfiguration *config = filled ? [UIButtonConfiguration filledButtonConfiguration]
                                           : [UIButtonConfiguration grayButtonConfiguration];
    config.titleLineBreakMode = NSLineBreakByTruncatingTail;
    config.baseForegroundColor = color;
    return config;
}

// ---------------------------------------------------------------------------
// Installer tab
// ---------------------------------------------------------------------------

@interface FXPInstallerViewController : UIViewController <UITableViewDataSource, UITableViewDelegate, UIDocumentPickerDelegate>
@property (nonatomic, strong) UITableView *tableView;
@property (nonatomic, strong) UIRefreshControl *refreshControl;
@property (nonatomic, copy) NSArray<NSString *> *localIPAFiles;
@property (nonatomic, strong) FXPAppInfo *appInfo;
@property (nonatomic, copy) NSString *ipaPath;
@property (nonatomic) BOOL installing;
@property (nonatomic, copy) NSString *installedBundleID;
@property (nonatomic, copy) NSString *installedAppName;
@property (nonatomic, copy) NSString *lastErrorText;
@property (nonatomic, strong) FXPBusyView *busyView;
- (void)importFromURL:(NSURL *)url;
@end

@interface FXPInstallerViewController ()
- (void)refreshPulled;
- (void)scanLocalIPAs;
- (void)chooseIPATapped;
- (void)beginParseIPAPath:(NSString *)path;
- (void)showBusy:(NSString *)message;
- (void)hideBusy;
- (void)presentMessage:(NSString *)title text:(NSString *)text;
- (void)installTapped;
- (void)openInstalledApp;
- (void)installAnotherTapped;
- (UITableViewCell *)infoCellWithTitle:(NSString *)title subtitle:(NSString *)subtitle
                                 image:(UIImage *)image symbol:(NSString *)symbol;
- (UITableViewCell *)detailCellWithLabel:(NSString *)label value:(NSString *)value valueColor:(UIColor *)valueColor;
- (UITableViewCell *)buttonCellWithTitle:(NSString *)title kind:(NSInteger)kind
                            buttonAction:(SEL)action enabled:(BOOL)enabled;
@end

@implementation FXPInstallerViewController

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"应用安装";
    self.view.backgroundColor = [UIColor systemGroupedBackgroundColor];
    self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithTitle:@"选择 IPA"
                                                                             style:UIBarButtonItemStylePlain
                                                                            target:self
                                                                            action:@selector(chooseIPATapped)];
    self.tableView = [[UITableView alloc] initWithFrame:CGRectZero style:UITableViewStyleInsetGrouped];
    self.tableView.translatesAutoresizingMaskIntoConstraints = NO;
    self.tableView.dataSource = self;
    self.tableView.delegate = self;
    self.tableView.rowHeight = UITableViewAutomaticDimension;
    self.tableView.estimatedRowHeight = 56.0;
    self.tableView.backgroundColor = [UIColor clearColor];
    [self.view addSubview:self.tableView];
    [NSLayoutConstraint activateConstraints:@[
        [self.tableView.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [self.tableView.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
        [self.tableView.topAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.topAnchor],
        [self.tableView.bottomAnchor constraintEqualToAnchor:self.view.bottomAnchor],
    ]];
    self.refreshControl = [[UIRefreshControl alloc] init];
    [self.refreshControl addTarget:self action:@selector(refreshPulled) forControlEvents:UIControlEventValueChanged];
    self.tableView.refreshControl = self.refreshControl;
    [self scanLocalIPAs];
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [self scanLocalIPAs];
}

- (void)refreshPulled {
    [self scanLocalIPAs];
    [self.refreshControl endRefreshing];
}

- (void)scanLocalIPAs {
    NSString *documents = [NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES) firstObject];
    if (!documents.length) { self.localIPAFiles = @[]; [self.tableView reloadData]; return; }
    NSFileManager *fm = NSFileManager.defaultManager;
    NSMutableArray<NSString *> *files = [NSMutableArray array];
    for (NSString *dir in @[documents, [documents stringByAppendingPathComponent:@"Inbox"]]) {
        NSArray<NSString *> *names = [fm contentsOfDirectoryAtPath:dir error:NULL];
        for (NSString *name in names) {
            if (![[name.pathExtension lowercaseString] isEqualToString:@"ipa"]) continue;
            [files addObject:[dir stringByAppendingPathComponent:name]];
        }
    }
    [files sortUsingSelector:@selector(localizedStandardCompare:)];
    self.localIPAFiles = files;
    [self.tableView reloadData];
}

- (void)chooseIPATapped {
    if (self.installing) return;
    UIDocumentPickerViewController *picker =
        [[UIDocumentPickerViewController alloc] initWithDocumentTypes:@[@"public.data"]
                                                               inMode:UIDocumentPickerModeImport];
    picker.delegate = self;
    picker.allowsMultipleSelection = NO;
    picker.modalPresentationStyle = UIModalPresentationFormSheet;
    [self presentViewController:picker animated:YES completion:nil];
}

- (void)documentPicker:(UIDocumentPickerViewController *)controller didPickDocumentsAtURLs:(NSArray<NSURL *> *)urls {
    (void)controller;
    NSURL *url = urls.firstObject;
    if (url) [self importFromURL:url];
}

- (void)documentPickerWasCancelled:(UIDocumentPickerViewController *)controller {
    (void)controller;
}

- (void)importFromURL:(NSURL *)url {
    if (![url isKindOfClass:[NSURL class]] || !url.isFileURL) return;
    [self loadViewIfNeeded];
    NSURL *strongURL = url;
    [self showBusy:@"正在导入 IPA…"];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        BOOL scoped = [strongURL startAccessingSecurityScopedResource];
        NSString *documents = [NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES) firstObject];
        NSError *error = nil;
        NSString *destination = nil;
        if (documents.length) {
            NSString *name = strongURL.lastPathComponent.length ? strongURL.lastPathComponent : @"imported.ipa";
            if (![[name.pathExtension lowercaseString] isEqualToString:@"ipa"]) {
                name = [name stringByAppendingString:@".ipa"];
            }
            destination = [documents stringByAppendingPathComponent:name];
            NSString *source = strongURL.path;
            if (![source isEqualToString:destination]) {
                NSFileManager *fm = NSFileManager.defaultManager;
                [fm removeItemAtPath:destination error:NULL];
                if (![fm copyItemAtPath:source toPath:destination error:&error]) destination = nil;
            }
        } else {
            error = FXPError(10, @"无法访问应用文档目录");
        }
        if (scoped) [strongURL stopAccessingSecurityScopedResource];
        dispatch_async(dispatch_get_main_queue(), ^{
            [self hideBusy];
            if (!destination) {
                [self presentMessage:@"无法导入 IPA" text:error.localizedDescription ?: @"文件复制失败"];
                return;
            }
            [self scanLocalIPAs];
            [self beginParseIPAPath:destination];
        });
    });
}

- (void)beginParseIPAPath:(NSString *)path {
    self.ipaPath = path;
    self.appInfo = nil;
    self.installedBundleID = nil;
    self.installedAppName = nil;
    self.lastErrorText = nil;
    self.installing = NO;
    [self.tableView reloadData];
    [self showBusy:@"正在读取安装包…"];
    NSString *strongPath = path;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSError *error = nil;
        FXPAppInfo *info = [FXPAppInfo infoWithIPAPath:strongPath error:&error];
        dispatch_async(dispatch_get_main_queue(), ^{
            [self hideBusy];
            if (!info) {
                self.lastErrorText = error.localizedDescription ?: @"无法解析安装包";
                [self presentMessage:@"无法读取安装包" text:self.lastErrorText];
                [self.tableView reloadData];
                return;
            }
            self.appInfo = info;
            self.lastErrorText = nil;
            [self.tableView reloadData];
            [self.tableView setContentOffset:CGPointZero animated:YES];
        });
    });
}

- (void)showBusy:(NSString *)message {
    if (!self.busyView) {
        self.busyView = [[FXPBusyView alloc] initWithMessage:message];
        [self.view addSubview:self.busyView];
        [NSLayoutConstraint activateConstraints:@[
            [self.busyView.centerXAnchor constraintEqualToAnchor:self.view.centerXAnchor],
            [self.busyView.centerYAnchor constraintEqualToAnchor:self.view.centerYAnchor],
        ]];
    }
    [self.busyView setMessage:message];
    self.busyView.hidden = NO;
    [self.view bringSubviewToFront:self.busyView];
}

- (void)hideBusy {
    self.busyView.hidden = YES;
}

- (void)presentMessage:(NSString *)title text:(NSString *)text {
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:title
                                                                   message:text
                                                            preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"好" style:UIAlertActionStyleDefault handler:nil]];
    [self presentViewController:alert animated:YES completion:nil];
}

- (void)installTapped {
    FXPAppInfo *info = self.appInfo;
    NSString *path = self.ipaPath;
    if (!info || !path.length || self.installing) return;
    self.installing = YES;
    self.lastErrorText = nil;
    [self.tableView reloadData];
    [self showBusy:@"正在安装，请稍候…"];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSError *error = nil;
        BOOL ok = FXPInstallIPA(path, info.bundleIdentifier, &error);
        dispatch_async(dispatch_get_main_queue(), ^{
            self.installing = NO;
            [self hideBusy];
            if (ok) {
                self.installedBundleID = info.bundleIdentifier;
                self.installedAppName = info.displayName;
                [self.tableView reloadData];
                UIAlertController *alert =
                    [UIAlertController alertControllerWithTitle:@"安装完成"
                                                        message:[NSString stringWithFormat:@"%@ 已安装。", info.displayName]
                                                 preferredStyle:UIAlertControllerStyleAlert];
                __weak typeof(self) weakSelf = self;
                [alert addAction:[UIAlertAction actionWithTitle:@"打开应用" style:UIAlertActionStyleDefault
                                                        handler:^(UIAlertAction *action) {
                    (void)action;
                    [weakSelf openInstalledApp];
                }]];
                [alert addAction:[UIAlertAction actionWithTitle:@"完成" style:UIAlertActionStyleCancel handler:nil]];
                [self presentViewController:alert animated:YES completion:nil];
            } else {
                self.lastErrorText = error.localizedDescription.length ? error.localizedDescription : @"安装失败（未知错误）";
                [self.tableView reloadData];
                [self presentMessage:@"安装失败" text:self.lastErrorText];
            }
        });
    });
}

- (void)openInstalledApp {
    if (!self.installedBundleID.length) return;
    if (!FXPOpenApplication(self.installedBundleID)) {
        [self presentMessage:@"无法打开应用" text:@"请回到主屏幕手动打开已安装的应用。"];
    }
}

- (void)installAnotherTapped {
    self.appInfo = nil;
    self.ipaPath = nil;
    self.installedBundleID = nil;
    self.installedAppName = nil;
    self.lastErrorText = nil;
    self.installing = NO;
    [self scanLocalIPAs];
    [self.tableView setContentOffset:CGPointZero animated:YES];
}

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
    (void)tableView;
    return self.appInfo ? 4 : 2;
}

- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    (void)tableView;
    if (self.appInfo) {
        if (section == 1) return @"安装包信息";
        if (section == 2) return @"权限与能力";
        if (section == 3) return @"安装";
        return nil;
    }
    return section == 1 ? @"本机 IPA 文件" : nil;
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    (void)tableView;
    if (!self.appInfo) {
        if (section == 0) return 2;
        return self.localIPAFiles.count ? (NSInteger)self.localIPAFiles.count : 1;
    }
    if (section == 0) return 1;
    if (section == 1) return 8;
    if (section == 2) return self.appInfo.permissions.count ? (NSInteger)self.appInfo.permissions.count : 1;
    if (self.installedBundleID.length) return 2;
    if (self.lastErrorText.length) return 2;
    return 1;
}

- (UITableViewCell *)infoCellWithTitle:(NSString *)title subtitle:(NSString *)subtitle
                                image:(UIImage *)image symbol:(NSString *)symbol {
    UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:nil];
    UIListContentConfiguration *content = [UIListContentConfiguration subtitleCellConfiguration];
    content.text = title;
    content.secondaryText = subtitle;
    content.textProperties.numberOfLines = 0;
    content.secondaryTextProperties.numberOfLines = 0;
    if (image) {
        content.image = image;
        content.imageProperties.maximumSize = CGSizeMake(32.0, 32.0);
        content.imageProperties.cornerRadius = 7.0;
    } else if (symbol.length) {
        UIImageSymbolConfiguration *size = [UIImageSymbolConfiguration configurationWithPointSize:22.0
                                                                                           weight:UIImageSymbolWeightRegular];
        content.image = [UIImage systemImageNamed:symbol withConfiguration:size];
        content.imageProperties.tintColor = [UIColor systemBlueColor];
    }
    cell.contentConfiguration = content;
    return cell;
}

- (UITableViewCell *)detailCellWithLabel:(NSString *)label value:(NSString *)value valueColor:(UIColor *)valueColor {
    UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:nil];
    UIListContentConfiguration *content = [UIListContentConfiguration subtitleCellConfiguration];
    content.text = label;
    content.textProperties.font = [UIFont preferredFontForTextStyle:UIFontTextStyleCaption1];
    content.textProperties.color = [UIColor secondaryLabelColor];
    content.secondaryText = value;
    content.secondaryTextProperties.font = [UIFont preferredFontForTextStyle:UIFontTextStyleSubheadline];
    content.secondaryTextProperties.color = valueColor ?: [UIColor labelColor];
    content.secondaryTextProperties.numberOfLines = 0;
    cell.contentConfiguration = content;
    cell.selectionStyle = UITableViewCellSelectionStyleNone;
    return cell;
}

- (UITableViewCell *)buttonCellWithTitle:(NSString *)title
                                   kind:(NSInteger)kind
                             buttonAction:(SEL)action
                                  enabled:(BOOL)enabled {
    FXPButtonCell *cell = [[FXPButtonCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:nil];
    UIButtonConfiguration *config;
    if (kind == 0) {
        config = FXPButtonConfig(YES, [UIColor whiteColor]);
        config.baseBackgroundColor = [UIColor systemBlueColor];
    } else if (kind == 1) {
        config = FXPButtonConfig(YES, [UIColor whiteColor]);
        config.baseBackgroundColor = [UIColor systemGreenColor];
    } else {
        config = FXPButtonConfig(NO, [UIColor systemBlueColor]);
    }
    [cell configureWithTitle:title style:config enabled:enabled];
    cell.button.tag = kind;
    [cell.button addTarget:self action:action forControlEvents:UIControlEventTouchUpInside];
    return cell;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    (void)tableView;
    FXPAppInfo *info = self.appInfo;
    if (!info) {
        if (indexPath.section == 0) {
            if (indexPath.row == 0) {
                return [self infoCellWithTitle:@"还没有选择安装包"
                                      subtitle:@"支持未签名、企业证书或已脱壳的 IPA；AppSync 会自动修复签名并完成安装。"
                                         image:nil
                                        symbol:@"square.and.arrow.down.on.square"];
            }
            return [self buttonCellWithTitle:@"选择 IPA 文件" kind:0 buttonAction:@selector(chooseIPATapped) enabled:YES];
        }
        if (self.localIPAFiles.count == 0) {
            return [self infoCellWithTitle:@"本机没有 IPA 文件"
                                  subtitle:@"可通过 Safari、AirDrop 下载，或把 IPA 拷到「文件」App 的「Fuxi 安装器」文件夹；也可以直接在文件 App 中共享到本应用。"
                                     image:nil
                                    symbol:@"doc.text"];
        }
        NSString *path = self.localIPAFiles[(NSUInteger)indexPath.row];
        NSDictionary *attrs = [NSFileManager.defaultManager attributesOfItemAtPath:path error:NULL];
        NSString *size = FXPFormatBytes([attrs[NSFileSize] unsignedLongLongValue]);
        UITableViewCell *cell = [self infoCellWithTitle:path.lastPathComponent
                                              subtitle:size
                                                 image:nil
                                                symbol:@"doc.text"];
        cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
        return cell;
    }
    if (indexPath.section == 0) {
        UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:nil];
        UIListContentConfiguration *content = [UIListContentConfiguration subtitleCellConfiguration];
        content.image = info.icon;
        content.imageProperties.maximumSize = CGSizeMake(72.0, 72.0);
        content.imageProperties.cornerRadius = 16.0;
        content.text = info.displayName;
        content.textProperties.font = [UIFont preferredFontForTextStyle:UIFontTextStyleTitle2];
        content.textProperties.numberOfLines = 0;
        content.secondaryText = [NSString stringWithFormat:@"%@ · %@", info.bundleIdentifier, info.version];
        content.secondaryTextProperties.font = [UIFont preferredFontForTextStyle:UIFontTextStyleSubheadline];
        content.secondaryTextProperties.numberOfLines = 0;
        cell.contentConfiguration = content;
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
        return cell;
    }
    if (indexPath.section == 1) {
        NSString *versionDisplay = info.buildVersion.length && ![info.buildVersion isEqualToString:info.version]
            ? [NSString stringWithFormat:@"%@ (%@)", info.version, info.buildVersion] : info.version;
        NSArray<NSArray<NSString *> *> *rows = @[
            @[@"Bundle ID", info.bundleIdentifier],
            @[@"版本", versionDisplay],
            @[@"安装包大小", FXPFormatBytes(info.ipaSize)],
            @[@"最低系统版本", info.minimumOS.length ? info.minimumOS : @"未声明"],
            @[@"架构", info.architectures],
            @[@"可执行文件", info.executableName],
            @[@"签名状态", info.signatureSummary],
            @[@"加密状态", info.encrypted ? @"已加密（需脱壳后才能运行）" : @"未加密 / 不适用"],
        ];
        NSArray<NSString *> *row = rows[(NSUInteger)indexPath.row];
        UIColor *color = nil;
        if (indexPath.row == 7 && info.encrypted) color = [UIColor systemOrangeColor];
        return [self detailCellWithLabel:row[0] value:row[1] valueColor:color];
    }
    if (indexPath.section == 2) {
        if (info.permissions.count == 0) {
            return [self detailCellWithLabel:@"未声明敏感权限"
                                       value:@"安装包没有在 Info.plist 中声明相机、麦克风、位置等权限。"
                                  valueColor:nil];
        }
        NSDictionary<NSString *, NSString *> *perm = info.permissions[(NSUInteger)indexPath.row];
        return [self detailCellWithLabel:perm[@"title"] value:perm[@"detail"] valueColor:nil];
    }
    if (self.installedBundleID.length) {
        if (indexPath.row == 0) {
            NSString *title = self.installedAppName.length
                ? [NSString stringWithFormat:@"打开 %@", self.installedAppName] : @"打开应用";
            return [self buttonCellWithTitle:title kind:1 buttonAction:@selector(openInstalledApp) enabled:YES];
        }
        return [self buttonCellWithTitle:@"安装其他 IPA" kind:2 buttonAction:@selector(installAnotherTapped) enabled:YES];
    }
    if (self.lastErrorText.length) {
        if (indexPath.row == 0) {
            return [self detailCellWithLabel:@"安装失败" value:self.lastErrorText valueColor:[UIColor systemRedColor]];
        }
        return [self buttonCellWithTitle:@"重新安装" kind:0 buttonAction:@selector(installTapped) enabled:!self.installing];
    }
    NSString *installTitle = self.installing ? @"正在安装…" : @"一键安装";
    return [self buttonCellWithTitle:installTitle kind:0 buttonAction:@selector(installTapped) enabled:!self.installing];
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if (self.appInfo || indexPath.section != 1) return;
    if (self.localIPAFiles.count == 0) return;
    if ((NSUInteger)indexPath.row >= self.localIPAFiles.count) return;
    [self beginParseIPAPath:self.localIPAFiles[(NSUInteger)indexPath.row]];
}

@end

// ---------------------------------------------------------------------------
// Installed apps tab
// ---------------------------------------------------------------------------

@interface FXPInstalledAppsViewController : UIViewController <UITableViewDataSource, UITableViewDelegate>
@property (nonatomic, strong) UITableView *tableView;
@property (nonatomic, copy) NSArray<FXPInstalledApp *> *apps;
@property (nonatomic, strong) UIActivityIndicatorView *spinner;
@property (nonatomic) BOOL loading;
@end

@interface FXPInstalledAppsViewController ()
- (void)reloadApps;
- (UIView *)emptyBackgroundView;
@end

@implementation FXPInstalledAppsViewController

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"已安装";
    self.view.backgroundColor = [UIColor systemGroupedBackgroundColor];
    self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemRefresh
                                                                                           target:self
                                                                                           action:@selector(reloadApps)];
    self.tableView = [[UITableView alloc] initWithFrame:CGRectZero style:UITableViewStyleInsetGrouped];
    self.tableView.translatesAutoresizingMaskIntoConstraints = NO;
    self.tableView.dataSource = self;
    self.tableView.delegate = self;
    self.tableView.rowHeight = UITableViewAutomaticDimension;
    self.tableView.estimatedRowHeight = 64.0;
    self.tableView.backgroundColor = [UIColor clearColor];
    [self.view addSubview:self.tableView];
    [NSLayoutConstraint activateConstraints:@[
        [self.tableView.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [self.tableView.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
        [self.tableView.topAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.topAnchor],
        [self.tableView.bottomAnchor constraintEqualToAnchor:self.view.bottomAnchor],
    ]];
    UIRefreshControl *refresh = [[UIRefreshControl alloc] init];
    [refresh addTarget:self action:@selector(reloadApps) forControlEvents:UIControlEventValueChanged];
    self.tableView.refreshControl = refresh;
    self.spinner = [[UIActivityIndicatorView alloc] initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleLarge];
    self.spinner.color = [UIColor secondaryLabelColor];
    self.apps = @[];
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [self reloadApps];
}

- (UIView *)emptyBackgroundView {
    UIView *view = [[UIView alloc] initWithFrame:CGRectZero];
    UILabel *label = [[UILabel alloc] init];
    label.translatesAutoresizingMaskIntoConstraints = NO;
    label.numberOfLines = 0;
    label.textAlignment = NSTextAlignmentCenter;
    label.font = [UIFont preferredFontForTextStyle:UIFontTextStyleSubheadline];
    label.textColor = [UIColor secondaryLabelColor];
    label.text = @"还没有已安装的用户应用\n在「安装」页选择 IPA 一键安装";
    [view addSubview:label];
    [NSLayoutConstraint activateConstraints:@[
        [label.centerXAnchor constraintEqualToAnchor:view.centerXAnchor],
        [label.centerYAnchor constraintEqualToAnchor:view.centerYAnchor],
        [label.leadingAnchor constraintGreaterThanOrEqualToAnchor:view.leadingAnchor constant:24.0],
        [label.trailingAnchor constraintLessThanOrEqualToAnchor:view.trailingAnchor constant:-24.0],
    ]];
    return view;
}

- (void)reloadApps {
    if (self.loading) { [self.tableView.refreshControl endRefreshing]; return; }
    self.loading = YES;
    if (self.apps.count == 0) {
        self.tableView.backgroundView = self.spinner;
        [self.spinner startAnimating];
    }
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSArray<FXPInstalledApp *> *apps = FXPListInstalledApps();
        dispatch_async(dispatch_get_main_queue(), ^{
            self.loading = NO;
            self.apps = apps;
            [self.spinner stopAnimating];
            if (apps.count) self.tableView.backgroundView = nil;
            else self.tableView.backgroundView = [self emptyBackgroundView];
            [self.tableView reloadData];
            [self.tableView.refreshControl endRefreshing];
        });
    });
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    (void)tableView; (void)section;
    return (NSInteger)self.apps.count;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    (void)tableView;
    FXPInstalledApp *app = self.apps[(NSUInteger)indexPath.row];
    UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:nil];
    UIListContentConfiguration *content = [UIListContentConfiguration subtitleCellConfiguration];
    content.image = app.icon;
    content.imageProperties.maximumSize = CGSizeMake(52.0, 52.0);
    content.imageProperties.cornerRadius = 12.0;
    content.text = app.name;
    content.textProperties.font = [UIFont preferredFontForTextStyle:UIFontTextStyleBody];
    content.textProperties.numberOfLines = 0;
    content.secondaryText = [NSString stringWithFormat:@"%@%@%@", app.bundleID,
                             app.version.length ? @" · " : @"", app.version];
    content.secondaryTextProperties.font = [UIFont preferredFontForTextStyle:UIFontTextStyleCaption1];
    content.secondaryTextProperties.numberOfLines = 0;
    cell.contentConfiguration = content;
    cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
    return cell;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    FXPInstalledApp *app = self.apps[(NSUInteger)indexPath.row];
    if (!FXPOpenApplication(app.bundleID)) {
        UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"无法打开应用"
                                                                       message:@"请回到主屏幕手动打开。"
                                                                preferredStyle:UIAlertControllerStyleAlert];
        [alert addAction:[UIAlertAction actionWithTitle:@"好" style:UIAlertActionStyleDefault handler:nil]];
        [self presentViewController:alert animated:YES completion:nil];
    }
}

- (UISwipeActionsConfiguration *)tableView:(UITableView *)tableView
trailingSwipeActionsConfigurationForRowAtIndexPath:(NSIndexPath *)indexPath {
    FXPInstalledApp *app = self.apps[(NSUInteger)indexPath.row];
    UIContextualAction *uninstall = [UIContextualAction contextualActionWithStyle:UIContextualActionStyleDestructive
                                                                             title:@"卸载"
                                                                           handler:^(UIContextualAction *action, UIView *sourceView, void (^completionHandler)(BOOL)) {
        (void)action; (void)sourceView;
        UIAlertController *confirm = [UIAlertController alertControllerWithTitle:@"卸载应用"
                                                                         message:[NSString stringWithFormat:@"确定卸载「%@」？", app.name]
                                                                  preferredStyle:UIAlertControllerStyleAlert];
        [confirm addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:^(UIAlertAction *a) {
            (void)a; completionHandler(NO);
        }]];
        [confirm addAction:[UIAlertAction actionWithTitle:@"卸载" style:UIAlertActionStyleDestructive handler:^(UIAlertAction *a) {
            (void)a;
            dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
                NSError *error = nil;
                BOOL ok = FXPUninstallApplication(app.bundleID, &error);
                dispatch_async(dispatch_get_main_queue(), ^{
                    completionHandler(ok);
                    if (!ok) {
                        UIAlertController *fail = [UIAlertController alertControllerWithTitle:@"卸载失败"
                                                                                      message:error.localizedDescription ?: @"未知错误"
                                                                               preferredStyle:UIAlertControllerStyleAlert];
                        [fail addAction:[UIAlertAction actionWithTitle:@"好" style:UIAlertActionStyleDefault handler:nil]];
                        [self presentViewController:fail animated:YES completion:nil];
                    } else {
                        [self reloadApps];
                    }
                });
            });
        }]];
        [self presentViewController:confirm animated:YES completion:nil];
    }];
    return [UISwipeActionsConfiguration configurationWithActions:@[uninstall]];
}

@end

// ---------------------------------------------------------------------------
// Application delegate
// ---------------------------------------------------------------------------

@interface FXPAppDelegate : UIResponder <UIApplicationDelegate>
@property (nonatomic, strong) UIWindow *window;
@property (nonatomic, strong) FXPInstallerViewController *installer;
@end

@implementation FXPAppDelegate

- (BOOL)application:(UIApplication *)application didFinishLaunchingWithOptions:(NSDictionary *)launchOptions {
    (void)application;
    self.window = [[UIWindow alloc] initWithFrame:UIScreen.mainScreen.bounds];
    FXPInstallerViewController *installer = [[FXPInstallerViewController alloc] init];
    UINavigationController *installerNav = [[UINavigationController alloc] initWithRootViewController:installer];
    installerNav.tabBarItem = [[UITabBarItem alloc] initWithTitle:@"安装"
                                                            image:[UIImage systemImageNamed:@"square.and.arrow.down"]
                                                    selectedImage:nil];
    FXPInstalledAppsViewController *installed = [[FXPInstalledAppsViewController alloc] init];
    UINavigationController *installedNav = [[UINavigationController alloc] initWithRootViewController:installed];
    installedNav.tabBarItem = [[UITabBarItem alloc] initWithTitle:@"已安装"
                                                            image:[UIImage systemImageNamed:@"square.grid.2x2"]
                                                    selectedImage:nil];
    UITabBarController *tabs = [[UITabBarController alloc] init];
    tabs.viewControllers = @[installerNav, installedNav];
    self.window.rootViewController = tabs;
    [self.window makeKeyAndVisible];
    self.installer = installer;
    id url = launchOptions[UIApplicationLaunchOptionsURLKey];
    if ([url isKindOfClass:[NSURL class]]) [self handleIncomingURL:(NSURL *)url];
    return YES;
}

- (BOOL)application:(UIApplication *)application openURL:(NSURL *)url
            options:(NSDictionary<UIApplicationOpenURLOptionsKey, id> *)options {
    (void)application; (void)options;
    [self handleIncomingURL:url];
    return YES;
}

- (void)handleIncomingURL:(NSURL *)url {
    if (![url isKindOfClass:[NSURL class]] || !url.isFileURL) return;
    if (![url.pathExtension.lowercaseString isEqualToString:@"ipa"]) return;
    UIViewController *root = self.window.rootViewController;
    if ([root isKindOfClass:[UITabBarController class]]) ((UITabBarController *)root).selectedIndex = 0;
    [self.installer importFromURL:url];
}

@end

int main(int argc, char *argv[]) {
    @autoreleasepool {
        return UIApplicationMain(argc, argv, nil, NSStringFromClass([FXPAppDelegate class]));
    }
}

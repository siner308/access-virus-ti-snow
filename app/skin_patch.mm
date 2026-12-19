// skin_patch.mm
#import "skin_patch.h"
#import <AppKit/AppKit.h>
#import <CoreText/CoreText.h>
#import <ImageIO/ImageIO.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#include <CommonCrypto/CommonDigest.h>
#include <algorithm>
#include <array>
#include <cmath>
#include <map>
#include <string>
#include <vector>

static NSString *const kSystemBundle = @"/Library/Application Support/Access Music/Virus TI/Common/Virus Control.bundle";

namespace {
struct Label {
    CGRect r;      // 픽셀, 왼쪽 위 기준
    NSString *ko;  // \n: 줄바꿈
    bool right = false; // 오른쪽 맞춤 (원본이 컨트롤 왼쪽에 오른쪽으로 붙여 쓴 라벨)
};
struct ImagePatch {
    int w = 0, h = 0; // 표를 만든 이미지의 크기: 다르면 다른 버전의 Access 파일이라 건드리지 않는다
    bool button = false;
    std::vector<Label> labels;
};
} // namespace

static NSString *koreanRoot(void)
{
    NSString *base = NSSearchPathForDirectoriesInDomains(NSApplicationSupportDirectory, NSUserDomainMask, YES).firstObject;
    return [[base stringByAppendingPathComponent:@"Virus Standalone"] stringByAppendingPathComponent:@"Access-ko"];
}

static NSString *sha1(NSData *d)
{
    unsigned char md[CC_SHA1_DIGEST_LENGTH];
    CC_SHA1(d.bytes, (CC_LONG)d.length, md);
    NSMutableString *s = [NSMutableString string];
    for (unsigned char c : md)
        [s appendFormat:@"%02x", c];
    return s;
}

static void parseTable(NSString *text, std::map<std::string, ImagePatch> &out)
{
    for (NSString *line in [text componentsSeparatedByString:@"\n"]) {
        if (line.length == 0 || [line hasPrefix:@"#"])
            continue;
        NSArray<NSString *> *f = [line componentsSeparatedByString:@"\t"];
        if (f.count < 9)
            continue;
        ImagePatch &p = out[f[0].UTF8String];
        p.w = f[1].intValue, p.h = f[2].intValue;
        p.button = [f[0] hasPrefix:@"BTN_"];
        Label l;
        l.r = CGRectMake(f[3].doubleValue, f[4].doubleValue, f[5].doubleValue, f[6].doubleValue);
        l.ko = [f[8] stringByReplacingOccurrencesOfString:@"\\n" withString:@"\n"];
        l.right = f.count > 9 && [f[9] isEqualToString:@"r"];
        p.labels.push_back(l);
    }
}

static double lum(const uint8_t *p) { return 0.3 * p[0] + 0.59 * p[1] + 0.11 * p[2]; }

// 한 줄을 칸 r(왼쪽 아래 기준 좌표)의 가운데에 그린다. 칸보다 많이 넓으면 줄인다. maxW: 넘어도 되는 폭
static void drawLine(CGContextRef ctx, NSString *s, CGRect r, double size, double maxW, CGColorRef color, bool right)
{
    CTFontRef font = nullptr;
    CTLineRef line = nullptr;
    double width = 0, asc = 0, desc = 0;
    for (;;) {
        if (font)
            CFRelease(font);
        if (line)
            CFRelease(line);
        // 작은 글자는 굵게: 한글은 같은 크기의 영어 대문자보다 획이 많아 흐려 보인다
        font = CTFontCreateWithName(size < 10 ? CFSTR("AppleSDGothicNeo-Bold") : CFSTR("AppleSDGothicNeo-SemiBold"), size, nullptr);
        NSDictionary *attrs = @{(id)kCTFontAttributeName : (__bridge id)font, (id)kCTForegroundColorAttributeName : (__bridge id)color};
        NSAttributedString *as = [[NSAttributedString alloc] initWithString:s attributes:attrs];
        line = CTLineCreateWithAttributedString((__bridge CFAttributedStringRef)as);
        CGFloat a, d;
        width = CTLineGetTypographicBounds(line, &a, &d, nullptr);
        asc = a, desc = d;
        if (width <= maxW || size <= 7.5)
            break;
        size -= 0.5;
    }
    // 한글의 눈에 보이는 높이는 대략 글꼴 크기의 0.72: 그 가운데를 칸의 가운데에 맞춘다
    const double x = std::round(right ? CGRectGetMaxX(r) - width : CGRectGetMidX(r) - width / 2);
    const double base = CGRectGetMidY(r) - size * 0.36;
    CGContextSetTextPosition(ctx, x, base);
    CTLineDraw(line, ctx);
    (void)asc, (void)desc;
    CFRelease(line);
    CFRelease(font);
}

static bool patchImage(NSString *src, NSString *dst, const ImagePatch &p)
{
    CGImageSourceRef is = CGImageSourceCreateWithURL((__bridge CFURLRef)[NSURL fileURLWithPath:src], nullptr);
    if (!is)
        return false;
    CGImageRef img = CGImageSourceCreateImageAtIndex(is, 0, nullptr);
    CFRelease(is);
    if (!img)
        return false;
    const int W = (int)CGImageGetWidth(img), H = (int)CGImageGetHeight(img);
    if (W != p.w || H != p.h) { // 다른 버전의 그림: 원본 그대로
        CGImageRelease(img);
        return false;
    }
    CGColorSpaceRef cs = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGContextRef ctx = CGBitmapContextCreate(nullptr, W, H, 8, W * 4, cs, kCGImageAlphaPremultipliedLast);
    CGContextDrawImage(ctx, CGRectMake(0, 0, W, H), img);
    CGImageRelease(img);
    uint8_t *px = (uint8_t *)CGBitmapContextGetData(ctx);
    auto at = [&](int x, int y) { return px + ((size_t)y * W + x) * 4; }; // y: 위에서부터

    struct Text {
        CGRect r;
        NSString *s;
        CGColorRef c;
        double maxW;
        bool right;
    };
    std::vector<Text> texts;
    for (const Label &l : p.labels) {
        const int x0 = std::max(1, (int)std::floor(l.r.origin.x) - 2);
        const int x1 = std::min(W - 2, (int)std::ceil(CGRectGetMaxX(l.r)) + 2);
        const int y0 = std::max(0, (int)std::floor(l.r.origin.y) - 1);
        const int y1 = std::min(H - 1, (int)std::ceil(CGRectGetMaxY(l.r)) + 1);
        // 그림 가장자리까지 차는 글자(작은 값 표시 스트립)는 지울 바탕이 없다: 원본대로
        if (x1 <= x0 || y1 < y0 || (!p.button && (l.r.origin.x < 1.5 || CGRectGetMaxX(l.r) > W - 1.5)))
            continue;
        // 칸 안의 픽셀을 밝기로 둘로 나눈다 (두 무리의 평균 사이를 문턱으로 몇 번 되풀이): 적은 쪽이 글자, 많은 쪽이 바탕.
        // 칸 바깥은 믿지 않는다: 라벨이 칸보다 좁은 어두운 띠 위에 있기도 하다
        double lo = 255, hi = 0;
        for (int y = y0; y <= y1; y++)
            for (int x = x0; x <= x1; x++)
                lo = std::min(lo, lum(at(x, y))), hi = std::max(hi, lum(at(x, y)));
        double cut = (lo + hi) / 2;
        int nlo = 0, nhi = 0;
        for (int it = 0; it < 8; it++) {
            double slo = 0, shi = 0;
            nlo = nhi = 0;
            for (int y = y0; y <= y1; y++)
                for (int x = x0; x <= x1; x++) {
                    const double v = lum(at(x, y));
                    if (v < cut)
                        slo += v, nlo++;
                    else
                        shi += v, nhi++;
                }
            if (!nlo || !nhi)
                break;
            cut = (slo / nlo + shi / nhi) / 2;
        }
        const bool textDark = nlo < nhi;
        auto isText = [&](const uint8_t *q) { return textDark ? lum(q) < cut : lum(q) >= cut; };
        // 글자색: 글자 무리에서 가장 진한(바탕과 먼) 픽셀
        const uint8_t *best = at(x0, y0);
        double bestv = textDark ? 999 : -1;
        for (int y = y0; y <= y1; y++)
            for (int x = x0; x <= x1; x++) {
                const uint8_t *q = at(x, y);
                const double v = lum(q);
                if (q[3] > 200 && (textDark ? v < bestv : v > bestv))
                    bestv = v, best = q;
            }
        const double a = best[3] ? best[3] / 255.0 : 1;
        CGColorRef col = CGColorCreateSRGB(best[0] / 255.0 / a, best[1] / 255.0 / a, best[2] / 255.0 / a, 1);
        // 바탕이 투명한 그림(패널 위에 겹쳐 그리는 것): 칸의 바탕 무리가 대부분 투명이면 지운 자리도 투명
        int clear = 0, nbg = 0;
        for (int y = y0; y <= y1; y++)
            for (int x = x0; x <= x1; x++)
                if (!isText(at(x, y)))
                    nbg++, clear += at(x, y)[3] < 40;
        if (nbg && clear * 2 > nbg) {
            for (int y = y0; y <= y1; y++)
                for (int x = x0; x <= x1; x++)
                    std::fill(at(x, y), at(x, y) + 4, 0);
        } else {
        // 글자를 지운다: 줄마다 바탕 무리 픽셀의 중간값 색. 칸 양옆 바깥 픽셀이 그 색과 비슷하면 둘 사이를 직선으로
        // 잇는다(바탕의 가로 그라데이션). 바탕 픽셀이 없는 줄은 윗줄의 색
        uint8_t prev[4] = {0, 0, 0, 0};
        bool havePrev = false;
        std::vector<std::array<uint8_t, 4>> rowBg;
        for (int y = y0; y <= y1; y++) {
            std::vector<std::pair<double, int>> bgpx;
            for (int x = x0; x <= x1; x++)
                if (!isText(at(x, y)))
                    bgpx.push_back({lum(at(x, y)), x});
            std::array<uint8_t, 4> c{};
            if (!bgpx.empty()) {
                std::nth_element(bgpx.begin(), bgpx.begin() + bgpx.size() / 2, bgpx.end());
                const uint8_t *m = at(bgpx[bgpx.size() / 2].second, y);
                std::copy(m, m + 4, c.begin());
                std::copy(m, m + 4, prev), havePrev = true;
            } else if (havePrev) {
                std::copy(prev, prev + 4, c.begin());
            }
            rowBg.push_back(c);
        }
        for (int y = y1; y >= y0; y--) // 위쪽 줄에 바탕이 없었으면 아랫줄 색으로
            if (y < y1 && rowBg[y - y0][3] == 0)
                rowBg[y - y0] = rowBg[y - y0 + 1];
        for (int y = y0; y <= y1; y++) {
            const auto &c = rowBg[y - y0];
            const uint8_t *L = at(x0 - 1, y), *R = at(x1 + 1, y);
            const double m = lum(c.data());
            const bool lin = std::fabs(lum(L) - m) < 16 && std::fabs(lum(R) - m) < 16;
            for (int x = x0; x <= x1; x++) {
                const double t = double(x - x0 + 1) / double(x1 - x0 + 2);
                uint8_t *q = at(x, y);
                for (int k = 0; k < 4; k++)
                    q[k] = lin ? (uint8_t)std::lround((1 - t) * L[k] + t * R[k]) : c[k];
            }
        }
        }
        // 넘어도 되는 폭: 칸의 1.35배나 10 px 더 넓은 쪽, 그림 밖으로는 안 나가게. 단추(BTN_)는 라벨이 하나라
        // 단추 폭을 다 써도 된다
        const double cx = CGRectGetMidX(l.r);
        const double room = 2 * std::min(cx - 1, W - 1 - cx);
        const double maxW = p.button ? room - 4 : std::min(room, std::max(l.r.size.width * 1.35, l.r.size.width + 10));
        texts.push_back({l.r, l.ko, col, l.right ? l.r.size.width + 4 : maxW, l.right});
    }
    CGContextSetShouldAntialias(ctx, true);
    CGContextSetShouldSmoothFonts(ctx, false);
    for (const Text &t : texts) {
        NSArray<NSString *> *lines = [t.s componentsSeparatedByString:@"\n"];
        const double lh = std::min(11.0, t.r.size.height / lines.count); // 두 줄 라벨을 한 줄로 옮길 때 너무 크지 않게
        for (NSUInteger i = 0; i < lines.count; i++) {
            // 왼쪽 아래 기준으로
            const double top = t.r.origin.y + (t.r.size.height - lh * lines.count) / 2; // 남는 높이는 위아래로 나눈다
            const CGRect r = CGRectMake(t.r.origin.x, H - (top + lh * (i + 1)), t.r.size.width, lh);
            drawLine(ctx, lines[i], r, std::max(9.0, lh * 1.05), t.maxW, t.c, t.right);
        }
        CGColorRelease(t.c);
    }
    CGImageRef out = CGBitmapContextCreateImage(ctx);
    CGContextRelease(ctx);
    CGColorSpaceRelease(cs);
    CGImageDestinationRef d = CGImageDestinationCreateWithURL((__bridge CFURLRef)[NSURL fileURLWithPath:dst],
                                                              (__bridge CFStringRef)UTTypePNG.identifier, 1, nullptr);
    bool ok = false;
    if (d) {
        CGImageDestinationAddImage(d, out, nullptr);
        ok = CGImageDestinationFinalize(d);
        CFRelease(d);
    }
    CGImageRelease(out);
    return ok;
}

NSString *VSKoreanAccessDir(NSString *accessLocation, NSString **error)
{
    NSFileManager *fm = NSFileManager.defaultManager;
    NSString *bundle = accessLocation.length ? [accessLocation stringByAppendingPathComponent:@"Virus Control.bundle"] : kSystemBundle;
    NSString *res = [bundle stringByAppendingPathComponent:@"Contents/Resources"];
    NSString *tablePath = [NSBundle.mainBundle pathForResource:@"labels-ko" ofType:@"tsv" inDirectory:@"skin"];
    NSData *table = tablePath ? [NSData dataWithContentsOfFile:tablePath] : nil;
    if (!table || ![fm fileExistsAtPath:res]) {
        if (error)
            *error = !table ? @"skin/labels-ko.tsv is missing from the app" : [res stringByAppendingString:@" not found"];
        return nil;
    }
    NSString *root = koreanRoot();
    NSString *outBundle = [root stringByAppendingPathComponent:@"Virus Control.bundle"];
    NSString *outRes = [outBundle stringByAppendingPathComponent:@"Contents/Resources"];
    // 표, 원본 위치, 원본 editor.xml의 수정 시각이 같으면 지난번 사본을 그대로 쓴다
    NSDate *mtime = [fm attributesOfItemAtPath:[res stringByAppendingPathComponent:@"editor.xml"] error:nil].fileModificationDate;
    // kDrawVersion: 그리는 방법을 바꾸면 올린다 (표가 같아도 다시 만든다)
    static const int kDrawVersion = 5;
    NSString *stamp = [NSString stringWithFormat:@"%d\n%@\n%@\n%.0f\n", kDrawVersion, sha1(table), res, mtime.timeIntervalSince1970];
    NSString *stampPath = [root stringByAppendingPathComponent:@"stamp"];
    if ([[NSString stringWithContentsOfFile:stampPath encoding:NSUTF8StringEncoding error:nil] isEqualToString:stamp] &&
        [fm fileExistsAtPath:[outRes stringByAppendingPathComponent:@"editor.xml"]])
        return root;

    NSError *e = nil;
    [fm removeItemAtPath:root error:nil];
    if (![fm createDirectoryAtPath:outRes withIntermediateDirectories:YES attributes:nil error:&e]) {
        if (error)
            *error = e.localizedDescription;
        return nil;
    }
    // Contents 아래 Resources 말고는 (MacOS의 플러그인 바이너리 등) 원본을 가리킨다
    for (NSString *n in [fm contentsOfDirectoryAtPath:[bundle stringByAppendingPathComponent:@"Contents"] error:nil])
        if (![n isEqualToString:@"Resources"])
            [fm createSymbolicLinkAtPath:[outBundle stringByAppendingPathComponent:[@"Contents" stringByAppendingPathComponent:n]]
                     withDestinationPath:[bundle stringByAppendingPathComponent:[@"Contents" stringByAppendingPathComponent:n]]
                                   error:nil];
    std::map<std::string, ImagePatch> patches;
    parseTable([[NSString alloc] initWithData:table encoding:NSUTF8StringEncoding], patches);
    int done = 0;
    for (NSString *n in [fm contentsOfDirectoryAtPath:res error:nil]) {
        NSString *src = [res stringByAppendingPathComponent:n], *dst = [outRes stringByAppendingPathComponent:n];
        auto it = patches.find(n.UTF8String);
        if (it != patches.end() && patchImage(src, dst, it->second)) {
            done++;
            continue;
        }
        [fm createSymbolicLinkAtPath:dst withDestinationPath:src error:nil];
    }
    // firmware.bin 등 번들 옆의 파일도
    if (accessLocation.length)
        for (NSString *n in [fm contentsOfDirectoryAtPath:accessLocation error:nil])
            if (![n isEqualToString:@"Virus Control.bundle"])
                [fm createSymbolicLinkAtPath:[root stringByAppendingPathComponent:n]
                         withDestinationPath:[accessLocation stringByAppendingPathComponent:n] error:nil];
    [stamp writeToFile:stampPath atomically:YES encoding:NSUTF8StringEncoding error:nil];
    NSLog(@"skin_patch: %d images in Korean -> %@", done, root);
    return root;
}

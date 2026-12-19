// manuals.mm - Access 매뉴얼 PDF 검색 (사용자의 Manuals/pdf 폴더, 레포·앱에는 매뉴얼이 없다)
// PDFKit으로 꺼낸 페이지 글자는 Manuals/cache/<이름>.json에 크기+수정 시각과 함께 둔다:
// 처음 한 번은 PDF 열 개를 여는 데 몇 초 걸리지만 다음부터는 JSON만 읽는다
#import "mcp.h"
#import <PDFKit/PDFKit.h>
#include <algorithm>
#include <cctype>
#include <cmath>
#include <string>
#include <vector>

static const int kCacheVersion = 1; // 글자 정리 방식을 바꾸면 올려서 캐시를 다시 만든다

namespace {
struct Manual {
    NSString *name; // 확장자 뺀 파일 이름 (도구 인자와 결과에 쓰는 이름)
    NSString *path;
    bool loaded = false;
    long long size = 0; // 읽었을 때의 파일 크기·수정 시각: 바뀌면 다시 읽는다
    double mtime = 0;
    std::vector<std::string> raw;   // 페이지 글자 그대로 (줄바꿈 유지, 읽기용)
    std::vector<std::string> flat;  // 공백을 한 칸으로 (스니펫용)
    std::vector<std::string> lower; // flat의 ASCII 소문자 (바이트 위치가 flat과 같다)
};
std::vector<Manual> gManuals;
} // namespace

static NSString *pdfDir(void) { return [VMSupportDir() stringByAppendingPathComponent:@"Manuals/pdf"]; }
static NSString *cacheDir(void) { return [VMSupportDir() stringByAppendingPathComponent:@"Manuals/cache"]; }

static NSString *missingHint(void)
{
    return [NSString stringWithFormat:@"No manuals found in %@. Open the Virus Standalone app once with the Access "
                                      @"installer so it can copy the manuals there.",
                                      pdfDir()];
}

// 폴더를 다시 훑어 목록을 맞춘다 (이미 읽은 매뉴얼은 그대로 둔다: 파일이 바뀌었으면 load가 캐시 키로 알아챈다)
static void scan(void)
{
    NSArray *files = [NSFileManager.defaultManager contentsOfDirectoryAtPath:pdfDir() error:nil] ?: @[];
    files = [files sortedArrayUsingSelector:@selector(localizedStandardCompare:)];
    std::vector<Manual> next;
    for (NSString *f in files) {
        if ([f.pathExtension caseInsensitiveCompare:@"pdf"] != NSOrderedSame || [f hasPrefix:@"."])
            continue;
        Manual m;
        m.name = f.stringByDeletingPathExtension;
        m.path = [pdfDir() stringByAppendingPathComponent:f];
        for (auto &old : gManuals)
            if ([old.path isEqualToString:m.path])
                m = std::move(old);
        next.push_back(std::move(m));
    }
    gManuals = std::move(next);
}

// PDF 글자의 흔한 찌꺼기를 정리한다: 합자(ﬁ 등) 때문에 "filter"가 검색되지 않는 일을 막는다
static NSString *cleanPage(NSString *s)
{
    // 보이지 않는 글자가 소스에 섞이지 않게 \u 이스케이프로 적는다
    static NSArray<NSArray<NSString *> *> *pairs = @[
        @[@"\uFB00", @"ff"], @[@"\uFB01", @"fi"], @[@"\uFB02", @"fl"], @[@"\uFB03", @"ffi"], @[@"\uFB04", @"ffl"],
        @[@"\u00A0", @" "], @[@"\u00AD", @""], @[@"\uFEFF", @""], @[@"\u200B", @""], @[@"\r\n", @"\n"],
        @[@"\r", @"\n"], @[@"\u2018", @"'"], @[@"\u2019", @"'"], @[@"\u201C", @"\""], @[@"\u201D", @"\""]];
    NSMutableString *m = [s mutableCopy];
    for (NSArray<NSString *> *p in pairs)
        [m replaceOccurrencesOfString:p[0] withString:p[1] options:NSLiteralSearch range:NSMakeRange(0, m.length)];
    return m;
}

static bool load(Manual &m, NSString **error)
{
    NSDictionary *attrs = [NSFileManager.defaultManager attributesOfItemAtPath:m.path error:nil];
    if (!attrs) {
        *error = [NSString stringWithFormat:@"Cannot read %@", m.path];
        return false;
    }
    const long long size = [attrs[NSFileSize] longLongValue];
    const double mtime = [attrs[NSFileModificationDate] timeIntervalSince1970];
    if (m.loaded && m.size == size && m.mtime == mtime)
        return true;

    NSString *cachePath = [cacheDir() stringByAppendingPathComponent:[m.name stringByAppendingPathExtension:@"json"]];
    NSArray *pages = nil;
    NSData *cached = [NSData dataWithContentsOfFile:cachePath];
    if (cached) {
        NSDictionary *c = [NSJSONSerialization JSONObjectWithData:cached options:0 error:nil];
        if ([c isKindOfClass:NSDictionary.class] && [c[@"version"] intValue] == kCacheVersion &&
            [c[@"size"] longLongValue] == size && std::fabs([c[@"mtime"] doubleValue] - mtime) < 0.001 &&
            [c[@"pages"] isKindOfClass:NSArray.class])
            pages = c[@"pages"];
    }
    if (!pages) {
        PDFDocument *doc = [[PDFDocument alloc] initWithURL:[NSURL fileURLWithPath:m.path]];
        if (!doc) {
            *error = [NSString stringWithFormat:@"PDFKit could not open %@", m.path.lastPathComponent];
            return false;
        }
        NSMutableArray *a = [NSMutableArray arrayWithCapacity:doc.pageCount];
        for (NSInteger i = 0; i < doc.pageCount; i++) {
            @autoreleasepool {
                [a addObject:cleanPage([doc pageAtIndex:i].string ?: @"")];
            }
        }
        pages = a;
        NSDictionary *c = @{@"version": @(kCacheVersion), @"size": @(size), @"mtime": @(mtime), @"pages": pages};
        NSData *d = [NSJSONSerialization dataWithJSONObject:c options:0 error:nil];
        [NSFileManager.defaultManager createDirectoryAtPath:cacheDir() withIntermediateDirectories:YES attributes:nil error:nil];
        if (![d writeToFile:cachePath atomically:YES])
            VMLog(@"cache write failed: %@", cachePath); // 캐시는 없어도 동작한다
        VMLog(@"extracted %lu pages from %@", (unsigned long)pages.count, m.path.lastPathComponent);
    }
    m.raw.clear();
    m.flat.clear();
    m.lower.clear();
    for (id p in pages) {
        const char *u = [p isKindOfClass:NSString.class] ? [p UTF8String] : "";
        std::string raw = u ? u : "";
        std::string flat;
        flat.reserve(raw.size());
        bool space = true; // 앞쪽 공백은 버린다
        auto ws = [](char c) { return c == ' ' || c == '\n' || c == '\t' || c == '\f' || c == '\v' || c == '\r'; };
        for (size_t i = 0; i < raw.size(); i++) {
            const char c = raw[i];
            // 줄 끝에서 끊긴 낱말("Vi-\nrus")은 검색과 스니펫에서 다시 붙인다 (읽기용 raw는 그대로)
            if (c == '-' && i > 0 && isalpha((unsigned char)raw[i - 1])) {
                size_t j = i + 1;
                bool newline = false;
                while (j < raw.size() && ws(raw[j]))
                    newline |= raw[j++] == '\n';
                if (newline && j < raw.size() && raw[j] >= 'a' && raw[j] <= 'z') {
                    i = j - 1;
                    continue;
                }
            }
            if (ws(c)) {
                if (!space)
                    flat += ' ';
                space = true;
            } else {
                flat += c;
                space = false;
            }
        }
        while (!flat.empty() && flat.back() == ' ')
            flat.pop_back();
        std::string lower = flat;
        for (char &c : lower)
            if (c >= 'A' && c <= 'Z')
                c = (char)(c - 'A' + 'a');
        m.raw.push_back(std::move(raw));
        m.flat.push_back(std::move(flat));
        m.lower.push_back(std::move(lower));
    }
    m.size = size;
    m.mtime = mtime;
    m.loaded = true;
    return true;
}

NSArray<NSDictionary *> *VMManualsList(NSString **error)
{
    scan();
    if (gManuals.empty()) {
        *error = missingHint();
        return nil;
    }
    NSMutableArray *out = [NSMutableArray array];
    for (auto &m : gManuals) {
        NSString *e = nil;
        if (!load(m, &e)) {
            [out addObject:@{@"name": m.name, @"error": e}];
            continue;
        }
        [out addObject:@{@"name": m.name, @"pages": @(m.raw.size())}];
    }
    return out;
}

// ---- 검색 ----

static bool isWordByte(unsigned char c) { return (c >= 'a' && c <= 'z') || (c >= '0' && c <= '9') || c >= 0x80; }

static std::vector<std::string> tokenize(NSString *query)
{
    std::string q = query.UTF8String ?: "";
    for (char &c : q)
        if (c >= 'A' && c <= 'Z')
            c = (char)(c - 'A' + 'a');
    std::vector<std::string> out;
    std::string cur;
    auto flush = [&] {
        if (!cur.empty() && std::find(out.begin(), out.end(), cur) == out.end())
            out.push_back(cur);
        cur.clear();
    };
    for (unsigned char c : q) {
        if (isWordByte(c))
            cur += (char)c;
        else
            flush();
    }
    flush();
    return out;
}

// 단어 앞머리에서 시작하는 자리만 센다 ("pattern"은 "patterns"에 맞고 "arp"는 "sharp"에 안 맞는다)
static void findAll(const std::string &hay, const std::string &needle, std::vector<size_t> &pos, size_t cap = 400)
{
    pos.clear();
    for (size_t p = hay.find(needle); p != std::string::npos && pos.size() < cap; p = hay.find(needle, p + 1))
        if (p == 0 || !isWordByte((unsigned char)hay[p - 1]))
            pos.push_back(p);
}

static std::string snippetAt(const std::string &flat, size_t center, size_t width = 400)
{
    size_t start = center > width * 2 / 5 ? center - width * 2 / 5 : 0;
    size_t end = std::min(flat.size(), start + width);
    if (end - start < width && end == flat.size())
        start = end > width ? end - width : 0;
    // 단어 중간에서 자르지 않는다 (20바이트 안에 공백이 있으면 거기서)
    if (start > 0) {
        const size_t sp = flat.find(' ', start);
        if (sp != std::string::npos && sp - start < 20)
            start = sp + 1;
    }
    if (end < flat.size()) {
        const size_t sp = flat.rfind(' ', end);
        if (sp != std::string::npos && sp > start && end - sp < 20)
            end = sp;
    }
    // UTF-8 문자 가운데서 자르지 않는다
    while (start > 0 && start < flat.size() && ((unsigned char)flat[start] & 0xC0) == 0x80)
        start--;
    while (end < flat.size() && ((unsigned char)flat[end] & 0xC0) == 0x80)
        end++;
    std::string s = flat.substr(start, end - start);
    if (start > 0)
        s = "…" + s;
    if (end < flat.size())
        s += "…";
    return s;
}

NSDictionary *VMManualsSearch(NSString *query, NSInteger limit, NSString **error)
{
    const std::vector<std::string> terms = tokenize(query ?: @"");
    if (terms.empty()) {
        *error = @"query is empty.";
        return nil;
    }
    scan();
    if (gManuals.empty()) {
        *error = missingHint();
        return nil;
    }
    for (auto &m : gManuals) {
        NSString *e = nil;
        if (!load(m, &e))
            VMLog(@"%@", e);
    }
    limit = std::clamp<NSInteger>(limit, 1, 50);
    const size_t nt = terms.size();
    std::string phrase;
    for (size_t i = 0; i < nt; i++)
        phrase += (i ? " " : "") + terms[i];

    struct Hit {
        size_t manual, page;
        std::vector<size_t> tf;
        size_t matched = 0, phraseCount = 0, phrasePos = 0;
        double score = 0;
    };
    std::vector<Hit> hits;
    std::vector<size_t> df(nt, 0);
    size_t totalPages = 0;
    std::vector<size_t> pos;
    for (size_t mi = 0; mi < gManuals.size(); mi++) {
        const Manual &m = gManuals[mi];
        for (size_t pi = 0; pi < m.lower.size(); pi++) {
            totalPages++;
            Hit h{mi, pi, std::vector<size_t>(nt, 0)};
            for (size_t t = 0; t < nt; t++) {
                findAll(m.lower[pi], terms[t], pos);
                h.tf[t] = pos.size();
                if (!pos.empty()) {
                    df[t]++;
                    h.matched++;
                }
            }
            if (h.matched == 0)
                continue;
            if (nt > 1 && h.matched == nt) {
                findAll(m.lower[pi], phrase, pos, 50);
                h.phraseCount = pos.size();
                if (!pos.empty())
                    h.phrasePos = pos[0];
            }
            hits.push_back(std::move(h));
        }
    }
    // 점수: 단어마다 (1 + ln tf) × idf, 낱말이 이어져 나오면(구절 일치) 크게 더한다
    std::vector<double> idf(nt);
    double idfSum = 0;
    for (size_t t = 0; t < nt; t++) {
        idf[t] = std::log(1.0 + (double)totalPages / (double)std::max<size_t>(df[t], 1));
        idfSum += idf[t];
    }
    size_t full = 0;
    for (auto &h : hits) {
        for (size_t t = 0; t < nt; t++)
            if (h.tf[t])
                h.score += (1.0 + std::log((double)h.tf[t])) * idf[t];
        if (h.phraseCount)
            h.score += (1.0 + std::log((double)h.phraseCount)) * idfSum;
        if (h.matched == nt)
            full++;
    }
    // 모든 단어가 들어간 페이지가 없으면 절반 이상 맞는 페이지라도 보여 준다
    const bool partial = full == 0;
    const size_t need = partial ? std::max<size_t>(1, (nt + 1) / 2) : nt;
    hits.erase(std::remove_if(hits.begin(), hits.end(), [&](const Hit &h) { return h.matched < need; }), hits.end());
    std::sort(hits.begin(), hits.end(), [](const Hit &a, const Hit &b) {
        if (a.matched != b.matched)
            return a.matched > b.matched;
        return a.score > b.score;
    });

    NSMutableArray *results = [NSMutableArray array];
    for (size_t i = 0; i < hits.size() && (NSInteger)i < limit; i++) {
        const Hit &h = hits[i];
        const Manual &m = gManuals[h.manual];
        const std::string &low = m.lower[h.page];
        // 스니펫 가운데: 구절 자리, 없으면 400바이트 안에 다른 검색어가 가장 많이 모인 자리
        size_t center = h.phrasePos;
        if (!h.phraseCount) {
            std::vector<std::vector<size_t>> all(nt);
            for (size_t t = 0; t < nt; t++)
                findAll(low, terms[t], all[t], 100);
            size_t best = 0;
            for (size_t t = 0; t < nt; t++)
                for (size_t p : all[t]) {
                    size_t near = 0;
                    for (size_t u = 0; u < nt; u++)
                        for (size_t q : all[u])
                            if ((q > p ? q - p : p - q) < 200) {
                                near++;
                                break;
                            }
                    if (near > best) {
                        best = near;
                        center = p;
                    }
                }
        }
        NSString *snip = @(snippetAt(m.flat[h.page], center).c_str()) ?: @"";
        NSMutableDictionary *r = [@{@"manual": m.name, @"page": @(h.page + 1), @"pages": @(m.raw.size()),
                                    @"score": [NSDecimalNumber decimalNumberWithString:[NSString stringWithFormat:@"%.2f", h.score]], @"snippet": snip} mutableCopy];
        if (partial) {
            NSMutableArray *missing = [NSMutableArray array];
            for (size_t t = 0; t < nt; t++)
                if (!h.tf[t])
                    [missing addObject:@(terms[t].c_str())];
            r[@"missing_terms"] = missing;
        }
        [results addObject:r];
    }
    NSMutableArray *termList = [NSMutableArray array];
    for (auto &t : terms)
        [termList addObject:@(t.c_str())];
    NSMutableDictionary *out = [@{@"query": query, @"terms": termList, @"match": partial ? @"partial" : @"all",
                                  @"matching_pages": @(hits.size()), @"results": results} mutableCopy];
    if (results.count == 0)
        out[@"hint"] = @"No page matched. The manuals are in English: try English synth terms or fewer words.";
    else if (partial)
        out[@"hint"] = @"No page contains every word; these pages contain most of them. Try other or fewer words.";
    else
        out[@"hint"] = @"Read a whole page with manuals_read_page {manual, page}.";
    return out;
}

// 이름은 정확히, 확장자 포함, 대소문자 무시, 아니면 하나로 좁혀지는 부분 문자열로 찾는다
static Manual *findManual(NSString *name, NSString **error)
{
    scan();
    NSString *n = name.stringByDeletingPathExtension;
    if ([name.pathExtension caseInsensitiveCompare:@"pdf"] != NSOrderedSame)
        n = name;
    for (auto &m : gManuals)
        if ([m.name caseInsensitiveCompare:n] == NSOrderedSame)
            return &m;
    Manual *found = nullptr;
    int count = 0;
    for (auto &m : gManuals)
        if ([m.name rangeOfString:n options:NSCaseInsensitiveSearch].location != NSNotFound) {
            found = &m;
            count++;
        }
    if (count == 1)
        return found;
    NSMutableArray *names = [NSMutableArray array];
    for (auto &m : gManuals)
        [names addObject:m.name];
    *error = gManuals.empty() ? missingHint()
                              : [NSString stringWithFormat:@"%@ manual \"%@\". Available: %@",
                                                           count ? @"Ambiguous" : @"No", name,
                                                           [names componentsJoinedByString:@", "]];
    return nullptr;
}

NSString *VMManualsReadPage(NSString *manual, NSInteger page, NSInteger count, NSString **error)
{
    Manual *m = findManual(manual ?: @"", error);
    if (!m || !load(*m, error))
        return nil;
    const NSInteger total = (NSInteger)m->raw.size();
    if (page < 1 || page > total) {
        *error = [NSString stringWithFormat:@"page must be 1..%ld for %@", (long)total, m->name];
        return nil;
    }
    count = std::clamp<NSInteger>(count, 1, 5);
    NSMutableString *out = [NSMutableString string];
    for (NSInteger p = page; p < page + count && p <= total; p++) {
        [out appendFormat:@"=== %@ — page %ld of %ld ===\n", m->name, (long)p, (long)total];
        NSString *text = @(m->raw[p - 1].c_str()) ?: @"";
        [out appendString:text.length ? text : @"(no text on this page; it may be an image)"];
        [out appendString:@"\n\n"];
    }
    return out;
}

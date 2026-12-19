// controls.mm - 한국어 컨트롤 설명표(help-ko.tsv: key<TAB>제목<TAB>설명) 검색
// 앱 번들에서는 Contents/Helpers/virus-mcp 옆의 ../Resources/help/help-ko.tsv,
// 빌드 폴더에서 바로 돌릴 때는 위로 올라가며 레포의 app/help/help-ko.tsv를 찾는다 (바이너리에 빌드 경로를 넣지 않으려고)
#import "mcp.h"
#include <algorithm>
#include <climits>
#include <mach-o/dyld.h>
#include <vector>

namespace {
struct Row {
    NSString *key, *title, *text;
};
} // namespace

static NSString *exeDir(void)
{
    char buf[PATH_MAX];
    uint32_t size = sizeof buf;
    if (_NSGetExecutablePath(buf, &size) != 0)
        return nil;
    char real[PATH_MAX];
    if (!realpath(buf, real))
        return nil;
    return @(real).stringByDeletingLastPathComponent;
}

static NSString *tsvPath(void)
{
    const char *env = getenv("VIRUS_HELP_TSV");
    if (env && *env)
        return @(env);
    NSFileManager *fm = NSFileManager.defaultManager;
    NSString *dir = exeDir();
    if (!dir)
        return nil;
    NSString *bundled = [dir stringByAppendingPathComponent:@"../Resources/help/help-ko.tsv"].stringByStandardizingPath;
    if ([fm fileExistsAtPath:bundled])
        return bundled;
    for (int up = 0; up < 5 && dir.length > 1; up++) {
        NSString *repo = [dir stringByAppendingPathComponent:@"app/help/help-ko.tsv"];
        if ([fm fileExistsAtPath:repo])
            return repo;
        dir = dir.stringByDeletingLastPathComponent;
    }
    return nil;
}

static const std::vector<Row> *rows(NSString **error)
{
    static std::vector<Row> table;
    static bool loaded = false;
    if (loaded)
        return &table;
    NSString *path = tsvPath();
    NSString *text = path ? [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:nil] : nil;
    if (!text) {
        *error = @"help-ko.tsv was not found next to the helper (../Resources/help/help-ko.tsv).";
        return nullptr;
    }
    for (NSString *line in [text componentsSeparatedByString:@"\n"]) {
        // UI/ 줄은 도움말 모드·안내판 자체의 문구라 컨트롤 설명이 아니다
        if (line.length == 0 || [line hasPrefix:@"#"] || [line hasPrefix:@"UI/"])
            continue;
        NSArray *f = [line componentsSeparatedByString:@"\t"];
        if (f.count < 3)
            continue;
        NSString *body = [[f[2] stringByReplacingOccurrencesOfString:@"\\n" withString:@"\n"]
            stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
        table.push_back({f[0], f[1], body});
    }
    loaded = true;
    VMLog(@"loaded %zu control explanations from %@", table.size(), path);
    return &table;
}

NSDictionary *VMControlsExplain(NSString *query, NSInteger limit, NSString **error)
{
    const std::vector<Row> *table = rows(error);
    if (!table)
        return nil;
    NSMutableCharacterSet *sep = [NSCharacterSet.whitespaceAndNewlineCharacterSet mutableCopy];
    [sep formUnionWithCharacterSet:NSCharacterSet.punctuationCharacterSet];
    NSMutableArray<NSString *> *terms = [NSMutableArray array];
    for (NSString *t in [query componentsSeparatedByCharactersInSet:sep])
        if (t.length && ![terms containsObject:t.lowercaseString])
            [terms addObject:t.lowercaseString];
    if (terms.count == 0) {
        *error = @"query is empty.";
        return nil;
    }
    limit = std::clamp<NSInteger>(limit, 1, 30);
    NSString *whole = [query stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];

    struct Scored {
        const Row *row;
        NSUInteger matched;
        double score;
    };
    std::vector<Scored> found;
    const NSStringCompareOptions ci = NSCaseInsensitiveSearch;
    for (const Row &r : *table) {
        NSUInteger matched = 0;
        double score = 0;
        for (NSString *t in terms) {
            // 키와 제목에 있으면 그 컨트롤 자체일 가능성이 높아 설명 본문보다 무겁게 친다
            const bool inKey = [r.key rangeOfString:t options:ci].location != NSNotFound;
            const bool inTitle = [r.title rangeOfString:t options:ci].location != NSNotFound;
            const bool inText = [r.text rangeOfString:t options:ci].location != NSNotFound;
            if (inKey || inTitle || inText)
                matched++;
            score += (inKey ? 3 : 0) + (inTitle ? 3 : 0) + (inText ? 1 : 0);
        }
        if (!matched)
            continue;
        if ([r.key.lastPathComponent caseInsensitiveCompare:whole] == NSOrderedSame)
            score += 10;
        else if ([r.key rangeOfString:whole options:ci].location != NSNotFound ||
                 [r.title rangeOfString:whole options:ci].location != NSNotFound)
            score += 5;
        found.push_back({&r, matched, score});
    }
    const NSUInteger nt = terms.count;
    const bool all = std::any_of(found.begin(), found.end(), [&](const Scored &s) { return s.matched == nt; });
    if (all)
        found.erase(std::remove_if(found.begin(), found.end(), [&](const Scored &s) { return s.matched < nt; }),
                    found.end());
    std::stable_sort(found.begin(), found.end(), [](const Scored &a, const Scored &b) {
        if (a.matched != b.matched)
            return a.matched > b.matched;
        return a.score > b.score;
    });
    NSMutableArray *results = [NSMutableArray array];
    for (size_t i = 0; i < found.size() && (NSInteger)i < limit; i++)
        [results addObject:@{@"key": found[i].row->key, @"title": found[i].row->title, @"text": found[i].row->text}];
    return @{@"query": query, @"match": found.empty() ? @"none" : (all ? @"all" : @"partial"),
             @"total": @(found.size()), @"results": results};
}

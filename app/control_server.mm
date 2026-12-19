// control_server.mm - see control_server.h
#import "control_server.h"
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/un.h>
#include <unistd.h>

@implementation VSControlServer {
    NSString *_path;
    VSControlHandler _handler;
    int _fd;
    dispatch_source_t _accept;
    dispatch_queue_t _queue;
}

- (instancetype)initWithPath:(NSString *)path handler:(VSControlHandler)handler
{
    if ((self = [super init])) {
        _path = path;
        _handler = handler;
        _fd = -1;
        _queue = dispatch_queue_create("virus-standalone.control", DISPATCH_QUEUE_CONCURRENT);
    }
    return self;
}

- (BOOL)start:(NSString **)error
{
    struct sockaddr_un addr = {};
    addr.sun_family = AF_UNIX;
    if (strlen(_path.fileSystemRepresentation) >= sizeof addr.sun_path) {
        *error = @"socket path too long";
        return NO;
    }
    strlcpy(addr.sun_path, _path.fileSystemRepresentation, sizeof addr.sun_path);
    unlink(addr.sun_path); // 지난 실행이 남긴 소켓 (앱은 한 번에 하나만 뜬다)
    _fd = socket(AF_UNIX, SOCK_STREAM, 0);
    if (_fd < 0) {
        *error = @"socket() failed";
        return NO;
    }
    const mode_t old = umask(0077); // 만들 때부터 이 사용자만
    const int rc = bind(_fd, (struct sockaddr *)&addr, sizeof addr);
    umask(old);
    if (rc != 0 || listen(_fd, 4) != 0) {
        *error = [NSString stringWithFormat:@"bind/listen failed: %s", strerror(errno)];
        close(_fd);
        _fd = -1;
        return NO;
    }
    chmod(addr.sun_path, 0600);
    _accept = dispatch_source_create(DISPATCH_SOURCE_TYPE_READ, (uintptr_t)_fd, 0, _queue);
    __weak VSControlServer *weak = self;
    const int lfd = _fd;
    dispatch_queue_t q = _queue;
    dispatch_source_set_event_handler(_accept, ^{
        const int c = accept(lfd, nullptr, nullptr);
        if (c < 0)
            return;
        dispatch_async(q, ^{
            VSControlServer *me = weak;
            if (me)
                [me serve:c];
            else
                close(c);
        });
    });
    dispatch_resume(_accept);
    return YES;
}

- (void)stop
{
    if (_accept)
        dispatch_source_cancel(_accept), _accept = nil;
    if (_fd >= 0)
        close(_fd), _fd = -1;
    unlink(_path.fileSystemRepresentation);
}

- (void)dealloc { [self stop]; }

static BOOL writeAll(int fd, NSData *d)
{
    const uint8_t *p = (const uint8_t *)d.bytes;
    size_t left = d.length;
    while (left > 0) {
        const ssize_t n = write(fd, p, left);
        if (n <= 0)
            return NO;
        p += n, left -= (size_t)n;
    }
    return YES;
}

// 한 연결: 줄 단위로 읽어 처리한다. 한 줄은 1 MB까지 (패턴 전체도 넉넉히 들어간다)
- (void)serve:(int)fd
{
    const struct timeval tv = {600, 0};
    setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, sizeof tv);
    NSMutableData *buf = [NSMutableData data];
    uint8_t chunk[8192];
    for (;;) {
        const ssize_t n = read(fd, chunk, sizeof chunk);
        if (n <= 0)
            break;
        [buf appendBytes:chunk length:(NSUInteger)n];
        if (buf.length > (1 << 20))
            break;
        for (;;) {
            const uint8_t *b = (const uint8_t *)buf.bytes;
            const void *nl = memchr(b, '\n', buf.length);
            if (!nl)
                break;
            const NSUInteger len = (NSUInteger)((const uint8_t *)nl - b);
            NSData *line = [buf subdataWithRange:NSMakeRange(0, len)];
            [buf replaceBytesInRange:NSMakeRange(0, len + 1) withBytes:nullptr length:0];
            if (line.length == 0)
                continue;
            if (!writeAll(fd, [self respond:line])) {
                close(fd);
                return;
            }
        }
    }
    close(fd);
}

- (NSData *)respond:(NSData *)line
{
    NSError *jerr = nil;
    id req = [NSJSONSerialization JSONObjectWithData:line options:0 error:&jerr];
    NSMutableDictionary *out = [NSMutableDictionary dictionary];
    if (![req isKindOfClass:NSDictionary.class]) {
        out[@"ok"] = @NO, out[@"error"] = @"invalid JSON request";
    } else {
        out[@"id"] = req[@"id"] ?: NSNull.null;
        __block NSDictionary *result = nil;
        __block NSString *error = nil;
        VSControlHandler h = _handler;
        dispatch_sync(dispatch_get_main_queue(), ^{
            @try {
                NSString *e = nil;
                result = h(req, &e);
                error = e;
            } @catch (NSException *ex) {
                error = ex.reason ?: @"exception";
            }
        });
        if (error) {
            out[@"ok"] = @NO, out[@"error"] = error;
        } else {
            out[@"ok"] = @YES, out[@"result"] = result ?: @{};
        }
    }
    NSMutableData *d = [[NSJSONSerialization dataWithJSONObject:out options:0 error:nil] mutableCopy];
    if (!d)
        d = [[@"{\"ok\":false,\"error\":\"unserializable result\"}" dataUsingEncoding:NSUTF8StringEncoding] mutableCopy];
    [d appendBytes:"\n" length:1];
    return d;
}

@end

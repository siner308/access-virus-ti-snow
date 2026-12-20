// app_link.mm - 앱의 제어 소켓(Unix domain stream, 한 줄에 JSON 하나)으로 명령을 보낸다
// 도구 호출마다 새로 연결한다: 앱이 재시작돼도 끊긴 연결을 들고 있을 일이 없고, 호출 빈도가 낮아 비용도 없다
#import "mcp.h"
#include <cerrno>
#include <cstring>
#include <fcntl.h>
#include <poll.h>
#include <string>
#include <sys/socket.h>
#include <sys/un.h>
#include <time.h>
#include <unistd.h>

static const int kTimeoutMs = 5000;
static const size_t kMaxResponse = 32u << 20; // 패턴·파라미터 목록이 커도 이 정도면 충분하다

static NSString *notRunning(void)
{
    return @"Virus Standalone 앱도, DAW 안의 TI Revive 플러그인도 실행 중이 아닙니다. 앱을 실행하거나 DAW에서 "
           @"TI Revive (Snow) 플러그인을 연 뒤 다시 시도하세요. (Neither the Virus Standalone app nor the TI Revive "
           @"plug-in in a DAW is running. Start the app, or open the TI Revive plug-in in Logic/GarageBand, and try again.)";
}

// 앱의 control.sock이 먼저, 없으면 DAW에서 도는 TI Revive 플러그인의 plugin.sock (scripts/install-au.sh로 설치한 것)
static NSArray<NSString *> *socketPaths(void)
{
    // 테스트용으로만 바꾼다 (가짜 서버를 실제 앱 자리에 띄우지 않으려고)
    const char *env = getenv("VIRUS_STANDALONE_SOCKET");
    if (env && *env)
        return @[ @(env) ];
    return @[ [VMSupportDir() stringByAppendingPathComponent:@"control.sock"],
              [VMSupportDir() stringByAppendingPathComponent:@"plugin.sock"] ];
}

static int64_t nowMs(void)
{
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (int64_t)ts.tv_sec * 1000 + ts.tv_nsec / 1000000;
}

// sun_path는 104바이트뿐이라 긴 홈 경로면 소켓이 있는 폴더로 들어가 상대 경로로 붙는다
static int connectUnix(NSString *path, int *err)
{
    int fd = socket(AF_UNIX, SOCK_STREAM, 0);
    if (fd < 0) {
        *err = errno;
        return -1;
    }
    int one = 1;
    setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, sizeof one);
    struct sockaddr_un sa = {};
    sa.sun_family = AF_UNIX;
    const char *full = path.fileSystemRepresentation;
    int rc;
    if (strlen(full) < sizeof sa.sun_path) {
        strlcpy(sa.sun_path, full, sizeof sa.sun_path);
        rc = connect(fd, (struct sockaddr *)&sa, sizeof sa);
    } else {
        const char *name = path.lastPathComponent.fileSystemRepresentation;
        int here = open(".", O_RDONLY);
        if (here < 0 || chdir(path.stringByDeletingLastPathComponent.fileSystemRepresentation) != 0 ||
            strlen(name) >= sizeof sa.sun_path) {
            *err = ENAMETOOLONG;
            if (here >= 0)
                close(here);
            close(fd);
            return -1;
        }
        strlcpy(sa.sun_path, name, sizeof sa.sun_path);
        rc = connect(fd, (struct sockaddr *)&sa, sizeof sa);
        const int saved = errno;
        fchdir(here);
        close(here);
        errno = saved;
    }
    if (rc != 0) {
        *err = errno;
        close(fd);
        return -1;
    }
    return fd;
}

static bool waitFd(int fd, short events, int64_t deadline)
{
    for (;;) {
        const int64_t left = deadline - nowMs();
        if (left <= 0)
            return false;
        struct pollfd p = {fd, events, 0};
        const int r = poll(&p, 1, (int)left);
        if (r > 0)
            return true;
        if (r == 0)
            return false;
        if (errno != EINTR)
            return false;
    }
}

NSDictionary *VMAppCommand(NSString *cmd, NSDictionary *args, NSString **error)
{
    static int nextId = 1;
    const int reqId = nextId++;
    // 인자를 먼저 넣고 id/cmd를 덮어써서, 모델이 인자에 cmd를 넣어 다른 명령을 부르지 못하게 한다
    NSMutableDictionary *req = [NSMutableDictionary dictionaryWithDictionary:args ?: @{}];
    req[@"id"] = @(reqId);
    req[@"cmd"] = cmd;
    NSData *body = [NSJSONSerialization dataWithJSONObject:req options:NSJSONWritingWithoutEscapingSlashes error:nil];
    if (!body) {
        *error = @"Could not encode the request as JSON.";
        return nil;
    }
    std::string out((const char *)body.bytes, body.length);
    out += '\n';

    int err = 0, fd = -1;
    for (NSString *path in socketPaths())
        if ((fd = connectUnix(path, &err)) >= 0)
            break;
    if (fd < 0) {
        if (err == ENOENT || err == ECONNREFUSED || err == ENOTDIR)
            *error = notRunning();
        else
            *error = [NSString stringWithFormat:@"%@ (connect: %s)", notRunning(), strerror(err)];
        return nil;
    }
    fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK);
    const int64_t deadline = nowMs() + kTimeoutMs;
    auto fail = [&](NSString *msg) -> NSDictionary * {
        close(fd);
        *error = msg;
        return nil;
    };
    NSString *timeout = @"앱이 5초 안에 응답하지 않았습니다. (The app did not answer within 5 s; it may be busy or hung.)";

    size_t sent = 0;
    while (sent < out.size()) {
        const ssize_t n = write(fd, out.data() + sent, out.size() - sent);
        if (n > 0) {
            sent += (size_t)n;
            continue;
        }
        if (n < 0 && errno == EINTR)
            continue;
        if (n < 0 && errno == EAGAIN) {
            if (!waitFd(fd, POLLOUT, deadline))
                return fail(timeout);
            continue;
        }
        return fail([NSString stringWithFormat:@"%@ (write: %s)", notRunning(), strerror(errno)]);
    }

    // 응답 줄을 읽는다. 다른 id의 줄(앱이 보낼 수 있는 알림 등)은 건너뛴다
    std::string buf;
    char chunk[65536];
    for (;;) {
        size_t nl;
        while ((nl = buf.find('\n')) != std::string::npos) {
            NSData *line = [NSData dataWithBytes:buf.data() length:nl];
            buf.erase(0, nl + 1);
            if (line.length == 0)
                continue;
            id obj = [NSJSONSerialization JSONObjectWithData:line options:0 error:nil];
            if (![obj isKindOfClass:NSDictionary.class])
                return fail(@"The app sent a response that is not a JSON object.");
            NSDictionary *resp = obj;
            if (![resp[@"id"] isKindOfClass:NSNumber.class] || [resp[@"id"] intValue] != reqId)
                continue;
            close(fd);
            if ([resp[@"ok"] boolValue]) {
                id result = resp[@"result"];
                return [result isKindOfClass:NSDictionary.class] ? result : (result ? @{@"result": result} : @{});
            }
            id e = resp[@"error"];
            *error = [e isKindOfClass:NSString.class] ? e : @"The app rejected the command (no reason given).";
            return nil;
        }
        if (buf.size() > kMaxResponse)
            return fail(@"The app's response was too large.");
        const ssize_t n = read(fd, chunk, sizeof chunk);
        if (n > 0) {
            buf.append(chunk, (size_t)n);
            continue;
        }
        if (n == 0)
            return fail(@"The app closed the connection without answering.");
        if (errno == EINTR)
            continue;
        if (errno == EAGAIN) {
            if (!waitFd(fd, POLLIN, deadline))
                return fail(timeout);
            continue;
        }
        return fail([NSString stringWithFormat:@"Reading from the app failed: %s", strerror(errno)]);
    }
}

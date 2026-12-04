// The Apple app (apple/): the Java VM that runs the manga extensions inside the app. Compiled only in the device
// build that links the VM (apple.yml: REELHOUSE_IOS_JVM, from the ios-jvm.yml runtime); the simulator build skips it.
#ifdef REELHOUSE_IOS_JVM
// iPhone only (CMake option REELHOUSE_IOS_JVM): the Java VM that runs manga extensions inside the app.
//
// The VM (Eclipse OpenJ9, interpreter only: iOS forbids JIT) is linked statically into the app (libopenj9.a from
// .github/workflows/ios-jvm.yml); its java.home and the Oneechan extension host jar are app resources under jvm/.
// This file boots it, registers the host's native callbacks and carries the host's JSON-RPC to and from the Rust
// core (src/exthost_ios.rs). The host's HTTP requests (`fetch`) are made here with NSURLSession, the iPhone's own
// network stack, without following redirects or touching cookies (OkHttp in the host does both, per hop).
#import <Foundation/Foundation.h>
#include <jni.h>
#include <pthread.h>
#include <string>
#include <vector>

extern "C" {
// Rust (src/exthost_ios.rs)
void rh_extjvm_reply(int64_t id, const uint8_t *data, size_t len);
void rh_extjvm_event(const uint8_t *data, size_t len);
}

namespace {
JavaVM *g_vm = nullptr;
jclass g_bridge = nullptr;
jmethodID g_call = nullptr;
jmethodID g_fetchResult = nullptr;
pthread_key_t g_detachKey;
NSURLSession *g_session = nil;
NSMutableDictionary<NSNumber *, NSURLSessionTask *> *g_tasks = nil;

// Threads that attach themselves (Rust request threads, NSURLSession's queue) detach when they end.
void detachAtExit(void *) {
    if (g_vm) g_vm->DetachCurrentThread();
}

JNIEnv *env() {
    JNIEnv *e = nullptr;
    if (g_vm->GetEnv(reinterpret_cast<void **>(&e), JNI_VERSION_10) == JNI_OK) return e;
    JavaVMAttachArgs args{JNI_VERSION_10, const_cast<char *>("reelhouse-native"), nullptr};
    if (g_vm->AttachCurrentThreadAsDaemon(reinterpret_cast<void **>(&e), &args) != JNI_OK) return nullptr;
    pthread_setspecific(g_detachKey, reinterpret_cast<void *>(1));
    return e;
}

std::vector<uint8_t> bytesOf(JNIEnv *e, jbyteArray a) {
    std::vector<uint8_t> out;
    if (!a) return out;
    const jsize n = e->GetArrayLength(a);
    out.resize(size_t(n));
    if (n) e->GetByteArrayRegion(a, 0, n, reinterpret_cast<jbyte *>(out.data()));
    return out;
}

jbyteArray arrayOf(JNIEnv *e, const void *data, size_t len) {
    jbyteArray a = e->NewByteArray(jsize(len));
    if (a && len) e->SetByteArrayRegion(a, 0, jsize(len), reinterpret_cast<const jbyte *>(data));
    return a;
}

void clearException(JNIEnv *e, const char *where) {
    if (e->ExceptionCheck()) {
        NSLog(@"[extjvm] Java exception in %s", where);
        e->ExceptionDescribe();
        e->ExceptionClear();
    }
}

NSData *json(id obj) {
    return [NSJSONSerialization dataWithJSONObject:obj options:0 error:nil] ?: [NSData data];
}

// The host's answer to a fetch, metadata (JSON) and raw body, on whatever thread NSURLSession calls back on.
void deliver(jlong fid, NSDictionary *meta, NSData *body) {
    JNIEnv *e = env();
    if (!e) return;
    NSData *m = json(meta);
    jbyteArray jm = arrayOf(e, m.bytes, m.length);
    jbyteArray jb = body ? arrayOf(e, body.bytes, body.length) : nullptr;
    e->CallStaticVoidMethod(g_bridge, g_fetchResult, fid, jm, jb);
    clearException(e, "fetchResult");
    e->DeleteLocalRef(jm);
    if (jb) e->DeleteLocalRef(jb);
}
} // namespace

// Redirects are answered to the host as they are: OkHttp follows them itself, with the cookies of each hop.
@interface RHExtNetDelegate : NSObject <NSURLSessionTaskDelegate>
@end
@implementation RHExtNetDelegate
- (void)URLSession:(NSURLSession *)session task:(NSURLSessionTask *)task willPerformHTTPRedirection:(NSHTTPURLResponse *)response
        newRequest:(NSURLRequest *)request completionHandler:(void (^)(NSURLRequest *))completionHandler {
    completionHandler(nil);
}
@end

namespace {
NSString *cookieLine(NSHTTPCookie *c) {
    NSMutableString *s = [NSMutableString stringWithFormat:@"%@=%@", c.name, c.value];
    if (c.domain.length) [s appendFormat:@"; Domain=%@", c.domain];
    if (c.path.length) [s appendFormat:@"; Path=%@", c.path];
    if (c.expiresDate) {
        NSDateFormatter *f = [NSDateFormatter new];
        f.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
        f.timeZone = [NSTimeZone timeZoneWithAbbreviation:@"GMT"];
        f.dateFormat = @"EEE, dd MMM yyyy HH:mm:ss 'GMT'";
        [s appendFormat:@"; Expires=%@", [f stringFromDate:c.expiresDate]];
    }
    if (c.isSecure) [s appendString:@"; Secure"];
    if (c.isHTTPOnly) [s appendString:@"; HttpOnly"];
    return s;
}

// JNI natives of oneechan.host.embedded.EmbeddedBridge
void JNICALL nComplete(JNIEnv *e, jclass, jlong id, jbyteArray response) {
    const auto b = bytesOf(e, response);
    rh_extjvm_reply(id, b.data(), b.size());
}

void JNICALL nEmit(JNIEnv *e, jclass, jbyteArray event) {
    const auto b = bytesOf(e, event);
    rh_extjvm_event(b.data(), b.size());
}

void JNICALL nFetch(JNIEnv *e, jclass, jlong fid, jbyteArray metaBytes, jbyteArray bodyBytes) {
    const auto mb = bytesOf(e, metaBytes);
    NSData *body = bodyBytes ? [NSData dataWithBytes:bytesOf(e, bodyBytes).data() length:size_t(e->GetArrayLength(bodyBytes))] : nil;
    NSDictionary *meta = [NSJSONSerialization JSONObjectWithData:[NSData dataWithBytes:mb.data() length:mb.size()] options:0 error:nil];
    NSString *idText = [NSString stringWithFormat:@"%lld", (long long)fid];
    NSURL *url = [meta isKindOfClass:NSDictionary.class] ? [NSURL URLWithString:meta[@"url"] ?: @""] : nil;
    if (!url) {
        deliver(fid, @{@"id": idText, @"error": @{@"code": @"NETWORK", @"message": @"Invalid address"}}, nil);
        return;
    }
    NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:url];
    req.HTTPMethod = meta[@"method"] ?: @"GET";
    req.HTTPShouldHandleCookies = NO;
    req.cachePolicy = NSURLRequestReloadIgnoringLocalCacheData;
    const double timeout = [meta[@"timeoutMillis"] doubleValue] / 1000.0;
    req.timeoutInterval = timeout > 0 ? timeout : 30;
    NSMutableArray<NSString *> *cookies = [NSMutableArray array];
    for (NSArray *h in meta[@"headers"] ?: @[]) {
        if (![h isKindOfClass:NSArray.class] || h.count != 2) continue;
        NSString *k = h[0], *v = h[1];
        NSString *low = k.lowercaseString;
        // NSURLSession sets these itself (and decodes the body when it asked for gzip/br)
        if ([low isEqualToString:@"accept-encoding"] || [low isEqualToString:@"content-length"] || [low isEqualToString:@"host"] ||
            [low isEqualToString:@"connection"])
            continue;
        if ([low isEqualToString:@"cookie"]) {
            [cookies addObject:v];
            continue;
        }
        [req addValue:v forHTTPHeaderField:k];
    }
    if (cookies.count) [req setValue:[cookies componentsJoinedByString:@"; "] forHTTPHeaderField:@"Cookie"];
    if (body) req.HTTPBody = body;

    NSURLSessionDataTask *task = [g_session dataTaskWithRequest:req completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
        @synchronized(g_tasks) {
            [g_tasks removeObjectForKey:@(fid)];
        }
        if (error || ![response isKindOfClass:NSHTTPURLResponse.class]) {
            NSString *code = error.code == NSURLErrorTimedOut ? @"TIMEOUT" : error.code == NSURLErrorCancelled ? @"CANCELLED" : @"NETWORK";
            deliver(fid, @{@"id": idText, @"error": @{@"code": code, @"message": error.localizedDescription ?: @"No answer"}}, nil);
            return;
        }
        NSHTTPURLResponse *r = (NSHTTPURLResponse *)response;
        NSMutableArray *headers = [NSMutableArray array];
        [r.allHeaderFields enumerateKeysAndObjectsUsingBlock:^(NSString *k, NSString *v, BOOL *) {
            NSString *low = k.lowercaseString;
            // the body arrives decoded; Set-Cookie comes merged with commas, so it is split again below
            if ([low isEqualToString:@"content-encoding"] || [low isEqualToString:@"content-length"] || [low isEqualToString:@"set-cookie"]) return;
            [headers addObject:@[k, v]];
        }];
        for (NSHTTPCookie *c in [NSHTTPCookie cookiesWithResponseHeaderFields:r.allHeaderFields forURL:r.URL ?: url])
            [headers addObject:@[@"Set-Cookie", cookieLine(c)]];
        deliver(fid,
                @{@"id": idText,
                  @"code": @(r.statusCode),
                  @"message": [NSHTTPURLResponse localizedStringForStatusCode:r.statusCode] ?: @"",
                  @"headers": headers},
                data ?: [NSData data]);
    }];
    @synchronized(g_tasks) {
        g_tasks[@(fid)] = task;
    }
    [task resume];
}

void JNICALL nFetchCancel(JNIEnv *, jclass, jlong fid) {
    NSURLSessionTask *t = nil;
    @synchronized(g_tasks) {
        t = g_tasks[@(fid)];
        [g_tasks removeObjectForKey:@(fid)];
    }
    [t cancel];
}

std::string expand(std::string s, const std::vector<std::pair<std::string, std::string>> &vars) {
    for (const auto &[k, v] : vars)
        for (size_t p; (p = s.find(k)) != std::string::npos;) s.replace(p, k.size(), v);
    return s;
}

void fail(char *err, int n, const std::string &why) {
    NSLog(@"[extjvm] %s", why.c_str());
    if (err && n > 0) snprintf(err, size_t(n), "%s", why.c_str());
}
} // namespace

extern "C" int rh_extjvm_start(const char *bundle, const char *data, char *err, int errLen) {
    if (g_vm) return 0;
    @autoreleasepool {
        const std::string res = std::string(bundle) + "/jvm";
        const std::string javaHome = res + "/jre", jar = res + "/oneechan-host.jar";
        NSString *caches = [NSSearchPathForDirectoriesInDomains(NSCachesDirectory, NSUserDomainMask, YES).firstObject stringByAppendingPathComponent:@"ext-host"];
        NSString *tmp = [NSTemporaryDirectory() stringByAppendingPathComponent:@"ext-host"];
        const std::string dataDir = std::string(data) + "/host", cacheDir = caches.UTF8String, tmpDir = tmp.UTF8String;
        for (const auto &d : {dataDir, cacheDir, tmpDir})
            [NSFileManager.defaultManager createDirectoryAtPath:@(d.c_str()) withIntermediateDirectories:YES attributes:nil error:nil];
        if (![NSFileManager.defaultManager fileExistsAtPath:@(jar.c_str())]) {
            fail(err, errLen, "the extension host is not in the app (jvm/oneechan-host.jar)");
            return 1;
        }

        std::vector<std::string> opts = {
            "-Djava.class.path=" + jar, "-Djava.home=" + javaHome, "-Xmx384m", "-Djava.io.tmpdir=" + tmpDir, "-Duser.home=" + dataDir,
            "-Djava.awt.headless=true", "-Dfile.encoding=UTF-8", "-Dsun.jnu.encoding=UTF-8", "-Doneechan.diagnostics=false",
        };
        // the VM's own options (jre/lib/oneechan-jvm.options): interpreter only, no bytecode verification, GC sizes
        NSString *file = [NSString stringWithContentsOfFile:@((javaHome + "/lib/oneechan-jvm.options").c_str()) encoding:NSUTF8StringEncoding error:nil];
        if (!file) {
            fail(err, errLen, "jre/lib/oneechan-jvm.options is missing");
            return 1;
        }
        const std::vector<std::pair<std::string, std::string>> vars = {
            {"${dataDir}", dataDir}, {"${cacheDir}", cacheDir}, {"${tmpDir}", tmpDir}, {"${javaHome}", javaHome}};
        for (NSString *line in [file componentsSeparatedByCharactersInSet:NSCharacterSet.newlineCharacterSet]) {
            NSString *t = [line stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
            if (t.length == 0 || [t hasPrefix:@"#"]) continue;
            opts.push_back(expand(t.UTF8String, vars));
        }
        std::vector<JavaVMOption> jopts;
        for (auto &o : opts) jopts.push_back(JavaVMOption{const_cast<char *>(o.c_str()), nullptr});
        JavaVMInitArgs args{JNI_VERSION_10, jint(jopts.size()), jopts.data(), JNI_FALSE};

        pthread_key_create(&g_detachKey, detachAtExit);
        JNIEnv *e = nullptr;
        const jint rc = JNI_CreateJavaVM(&g_vm, reinterpret_cast<void **>(&e), &args);
        if (rc != JNI_OK || !e) {
            g_vm = nullptr;
            fail(err, errLen, "JNI_CreateJavaVM failed (" + std::to_string(rc) + ")");
            return 1;
        }
        jclass cls = e->FindClass("oneechan/host/embedded/EmbeddedBridge");
        if (!cls) {
            clearException(e, "FindClass");
            fail(err, errLen, "the extension host class was not found");
            return 1;
        }
        g_bridge = static_cast<jclass>(e->NewGlobalRef(cls));
        JNINativeMethod natives[] = {
            {const_cast<char *>("complete"), const_cast<char *>("(J[B)V"), reinterpret_cast<void *>(nComplete)},
            {const_cast<char *>("emit"), const_cast<char *>("([B)V"), reinterpret_cast<void *>(nEmit)},
            {const_cast<char *>("fetch"), const_cast<char *>("(J[B[B)V"), reinterpret_cast<void *>(nFetch)},
            {const_cast<char *>("fetchCancel"), const_cast<char *>("(J)V"), reinterpret_cast<void *>(nFetchCancel)},
        };
        if (e->RegisterNatives(g_bridge, natives, 4) != JNI_OK) {
            clearException(e, "RegisterNatives");
            fail(err, errLen, "could not register the host's native methods");
            return 1;
        }
        g_call = e->GetStaticMethodID(g_bridge, "call", "(J[B)V");
        g_fetchResult = e->GetStaticMethodID(g_bridge, "fetchResult", "(J[B[B)V");
        jmethodID start = e->GetStaticMethodID(g_bridge, "start", "([B)Ljava/lang/String;");
        if (!g_call || !g_fetchResult || !start) {
            clearException(e, "GetStaticMethodID");
            fail(err, errLen, "the extension host has another interface than expected");
            return 1;
        }

        NSURLSessionConfiguration *cfg = NSURLSessionConfiguration.ephemeralSessionConfiguration;
        cfg.HTTPCookieStorage = nil;
        cfg.HTTPShouldSetCookies = NO;
        cfg.URLCache = nil;
        cfg.HTTPMaximumConnectionsPerHost = 6;
        g_session = [NSURLSession sessionWithConfiguration:cfg delegate:[RHExtNetDelegate new] delegateQueue:nil];
        g_tasks = [NSMutableDictionary dictionary];

        NSData *config = json(@{@"dataDir": @(dataDir.c_str()), @"cacheDir": @(cacheDir.c_str()), @"tmpDir": @(tmpDir.c_str())});
        jbyteArray jc = arrayOf(e, config.bytes, config.length);
        jstring problem = static_cast<jstring>(e->CallStaticObjectMethod(g_bridge, start, jc));
        clearException(e, "start");
        e->DeleteLocalRef(jc);
        if (problem) {
            const char *p = e->GetStringUTFChars(problem, nullptr);
            fail(err, errLen, std::string("the extension host did not start: ") + (p ? p : "?"));
            if (p) e->ReleaseStringUTFChars(problem, p);
            return 1;
        }
        NSLog(@"[extjvm] Java VM and extension host started");
        g_vm->DetachCurrentThread();
    }
    return 0;
}

extern "C" void rh_extjvm_call(int64_t id, const uint8_t *req, size_t len) {
    JNIEnv *e = g_vm ? env() : nullptr;
    if (!e) {
        static const char msg[] = "{\"id\":\"\",\"error\":{\"code\":\"INTERNAL\",\"message\":\"The Java VM is not running\"}}";
        rh_extjvm_reply(id, reinterpret_cast<const uint8_t *>(msg), sizeof(msg) - 1);
        return;
    }
    jbyteArray a = arrayOf(e, req, len);
    e->CallStaticVoidMethod(g_bridge, g_call, jlong(id), a);
    clearException(e, "call");
    e->DeleteLocalRef(a);
}

#endif // REELHOUSE_IOS_JVM

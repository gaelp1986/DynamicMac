// Reads and controls the system's Now Playing session (what Control Center shows) through MediaRemote.
//
// Since macOS 15.4 MediaRemote answers ordinary apps with empty info, but it still answers
// Apple's own /usr/bin/perl. So DynamicMac runs `perl`, which loads this library and calls
// dynamicmac_stream(). It never returns: it prints one JSON object per line on stdout whenever
// something changes, reads commands from stdin, and exits once stdin closes (DynamicMac quit or crashed).
// Nothing runs on a timer; between changes the process sleeps in its run loop.

#import <Foundation/Foundation.h>
#include <dlfcn.h>
#include <unistd.h>

static void (*GetInfo)(dispatch_queue_t, void (^)(CFDictionaryRef));
static void (*GetIsPlaying)(dispatch_queue_t, void (^)(Boolean));
static void (*GetClient)(dispatch_queue_t, void (^)(id));
static void (*GetPID)(dispatch_queue_t, void (^)(int));
static CFStringRef (*ClientBundleID)(id);
static CFStringRef (*ClientParentBundleID)(id);
static void (*Register)(dispatch_queue_t);
static Boolean (*SendCommand)(int, CFDictionaryRef);
static void (*SetElapsedTime)(double);

static BOOL fetchScheduled;
static NSString *lastKey;    // Everything that was printed last time, to skip repeats.
static NSString *lastSong;   // Artwork is sent again for each song, even if it is the same picture.
static NSUInteger lastArtworkHash;

/// NO if the message could not be encoded, so the caller doesn't remember it as sent.
static BOOL emit(NSDictionary *message) {
    if (![NSJSONSerialization isValidJSONObject:message]) return NO;
    NSData *json = [NSJSONSerialization dataWithJSONObject:message options:0 error:nil];
    if (!json) return NO;
    NSMutableData *line = [json mutableCopy];
    [line appendBytes:"\n" length:1];
    const char *bytes = line.bytes;
    size_t left = line.length;
    while (left > 0) {
        ssize_t n = write(STDOUT_FILENO, bytes, left);
        if (n <= 0) exit(0); // DynamicMac is gone.
        bytes += n; left -= (size_t)n;
    }
    return YES;
}

/// Cheap FNV-1a over the bytes, so a picture is sent once rather than with every update.
static NSUInteger hashData(NSData *data) {
    uint64_t h = 1469598103934665603ULL;
    const uint8_t *p = data.bytes;
    for (NSUInteger i = 0; i < data.length; i++) h = (h ^ p[i]) * 1099511628211ULL;
    return (NSUInteger)(h ? h : 1);
}

/// Any app or web page sets these. A lone UTF-16 surrogate would make the JSON encoder give up, so re-encode lossily.
static NSString *string(id value) {
    if (![value isKindOfClass:NSString.class]) return @"";
    NSData *utf8 = [value dataUsingEncoding:NSUTF8StringEncoding allowLossyConversion:YES];
    return utf8 ? [[NSString alloc] initWithData:utf8 encoding:NSUTF8StringEncoding] ?: @"" : @"";
}
/// Live streams report an infinite duration, which JSON can't hold; 0 means unknown.
static double number(id value) {
    double d = [value isKindOfClass:NSNumber.class] ? [value doubleValue] : 0;
    // Anything past about four months is nonsense, and a huge value would break the time shown.
    return isfinite(d) && fabs(d) < 1e7 ? d : 0;
}
static BOOL isInfinite(id value) { return [value isKindOfClass:NSNumber.class] && isinf([value doubleValue]); }

static void publish(NSDictionary *info, BOOL playing, NSString *app, NSString *parent, int pid) {
    NSString *title = string(info[@"kMRMediaRemoteNowPlayingInfoTitle"]);
    if (title.length == 0) {
        if (![lastKey isEqualToString:@""]) (void)emit(@{});
        lastKey = @""; lastSong = nil; lastArtworkHash = 0;
        return;
    }
    NSString *artist = string(info[@"kMRMediaRemoteNowPlayingInfoArtist"]);
    NSString *album = string(info[@"kMRMediaRemoteNowPlayingInfoAlbum"]);
    double duration = number(info[@"kMRMediaRemoteNowPlayingInfoDuration"]);
    double elapsed = number(info[@"kMRMediaRemoteNowPlayingInfoElapsedTime"]);
    double rate = number(info[@"kMRMediaRemoteNowPlayingInfoPlaybackRate"]);
    // Elapsed time is as of the timestamp; the player only updates it on play, pause and seek.
    id stamp = info[@"kMRMediaRemoteNowPlayingInfoTimestamp"];
    double position = elapsed;
    if (playing && [stamp isKindOfClass:NSDate.class]) position += -[stamp timeIntervalSinceNow] * (rate > 0 ? rate : 1);
    if (!isfinite(position)) position = 0;

    NSMutableDictionary *message = [@{
        @"app": parent.length ? parent : app, @"pid": @(pid),
        @"title": title, @"artist": artist, @"album": album,
        @"duration": @(duration), @"position": @(position), @"playing": @(playing),
    } mutableCopy];
    // A web page (WebKit plays it in a helper process): DynamicMac treats its covers with care, since
    // sites like YouTube report each ad as an ordinary item with the ad's own thumbnail.
    if ([app hasPrefix:@"com.apple.WebKit"]) message[@"web"] = @YES;
    if (isInfinite(info[@"kMRMediaRemoteNowPlayingInfoDuration"])) message[@"live"] = @YES;

    NSString *song = [@[message[@"app"], title, artist, album] componentsJoinedByString:@"\x1f"];
    if (![song isEqualToString:lastSong]) { lastSong = song; lastArtworkHash = 0; }
    id artwork = info[@"kMRMediaRemoteNowPlayingInfoArtworkData"];
    BOOL sendsArtwork = NO;
    if ([artwork isKindOfClass:NSData.class] && [artwork length] > 0 && [artwork length] <= 16000000) {
        NSUInteger h = hashData(artwork);
        if (h != lastArtworkHash) { lastArtworkHash = h; sendsArtwork = YES; }
    }

    NSString *key = [NSString stringWithFormat:@"%@\x1f%d\x1f%g\x1f%d\x1f%g\x1f%g\x1f%@", song, playing, duration,
                     message[@"live"] != nil, elapsed, rate,
                     [stamp isKindOfClass:NSDate.class] ? @([stamp timeIntervalSinceReferenceDate]) : @0];
    if (!sendsArtwork && [key isEqualToString:lastKey]) return;
    if (sendsArtwork) message[@"artwork"] = [artwork base64EncodedStringWithOptions:0];
    if (emit(message)) lastKey = key; else lastArtworkHash = 0;
}

static void fetch(void) {
    dispatch_queue_t q = dispatch_get_main_queue();
    GetInfo(q, ^(CFDictionaryRef raw) {
        NSDictionary *info = raw ? [(__bridge NSDictionary *)raw copy] : @{};
        GetIsPlaying(q, ^(Boolean isPlaying) {
            BOOL playing = isPlaying || number(info[@"kMRMediaRemoteNowPlayingInfoPlaybackRate"]) > 0;
            GetPID(q, ^(int pid) {
                if (!GetClient) return publish(info, playing, @"", @"", pid);
                GetClient(q, ^(id client) {
                    NSString *app = client && ClientBundleID ? (__bridge NSString *)ClientBundleID(client) : nil;
                    // Web pages play from a WebKit helper; the parent is the browser itself.
                    NSString *parent = client && ClientParentBundleID ? (__bridge NSString *)ClientParentBundleID(client) : nil;
                    publish(info, playing, app ?: @"", parent ?: @"", pid);
                });
            });
        });
    });
}

/// A song change sends several notifications in a burst; read the state once.
static void fetchSoon(void) {
    if (fetchScheduled) return;
    fetchScheduled = YES;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 50 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
        fetchScheduled = NO;
        fetch();
    });
}

static void handle(NSString *line) {
    // Command numbers from MediaRemote: 0 play, 1 pause, 2 toggle, 4 next, 5 previous.
    if ([line isEqualToString:@"toggle"]) SendCommand(2, NULL);
    else if ([line isEqualToString:@"play"]) SendCommand(0, NULL);
    else if ([line isEqualToString:@"pause"]) SendCommand(1, NULL);
    else if ([line isEqualToString:@"next"]) SendCommand(4, NULL);
    else if ([line isEqualToString:@"previous"]) SendCommand(5, NULL);
    else if ([line hasPrefix:@"seek "] && SetElapsedTime) SetElapsedTime([[line substringFromIndex:5] doubleValue]);
    else if ([line isEqualToString:@"refresh"]) { lastKey = nil; fetchSoon(); }
}

static dispatch_source_t commandSource;

static void readCommands(void) {
    static NSMutableData *buffer;
    buffer = [NSMutableData data];
    dispatch_source_t source = dispatch_source_create(DISPATCH_SOURCE_TYPE_READ, STDIN_FILENO, 0, dispatch_get_main_queue());
    dispatch_source_set_event_handler(source, ^{
        char chunk[512];
        ssize_t n = read(STDIN_FILENO, chunk, sizeof chunk);
        if (n <= 0) exit(0); // Stdin closed: DynamicMac quit or crashed.
        [buffer appendBytes:chunk length:(NSUInteger)n];
        const char *start = buffer.bytes, *newline;
        NSUInteger used = 0;
        while ((newline = memchr(start + used, '\n', buffer.length - used))) {
            NSUInteger length = (NSUInteger)(newline - (start + used));
            NSString *line = [[NSString alloc] initWithBytes:start + used length:length encoding:NSUTF8StringEncoding];
            used += length + 1;
            if (line) handle(line);
        }
        [buffer replaceBytesInRange:NSMakeRange(0, used) withBytes:NULL length:0];
    });
    dispatch_resume(source);
    commandSource = source; // Keeps it alive.
}

static NSString *constant(void *library, const char *name, NSString *fallback) {
    CFStringRef *value = dlsym(library, name);
    return value && *value ? (__bridge NSString *)*value : fallback;
}

__attribute__((visibility("default"))) void dynamicmac_stream(void) {
    @autoreleasepool {
        void *mr = dlopen("/System/Library/PrivateFrameworks/MediaRemote.framework/MediaRemote", RTLD_NOW);
        if (mr) {
            GetInfo = dlsym(mr, "MRMediaRemoteGetNowPlayingInfo");
            GetIsPlaying = dlsym(mr, "MRMediaRemoteGetNowPlayingApplicationIsPlaying");
            GetClient = dlsym(mr, "MRMediaRemoteGetNowPlayingClient");
            GetPID = dlsym(mr, "MRMediaRemoteGetNowPlayingApplicationPID");
            ClientBundleID = dlsym(mr, "MRNowPlayingClientGetBundleIdentifier");
            ClientParentBundleID = dlsym(mr, "MRNowPlayingClientGetParentAppBundleIdentifier");
            Register = dlsym(mr, "MRMediaRemoteRegisterForNowPlayingNotifications");
            SendCommand = dlsym(mr, "MRMediaRemoteSendCommand");
            SetElapsedTime = dlsym(mr, "MRMediaRemoteSetElapsedTime");
        }
        if (!GetInfo || !GetIsPlaying || !GetPID || !Register || !SendCommand) {
            emit(@{@"error": @"MediaRemote is missing"});
            exit(2);
        }
        signal(SIGPIPE, SIG_IGN); // A failed write exits cleanly instead.
        Register(dispatch_get_main_queue());
        NSNotificationCenter *center = NSNotificationCenter.defaultCenter;
        for (NSString *name in @[
            constant(mr, "kMRMediaRemoteNowPlayingInfoDidChangeNotification", @"kMRMediaRemoteNowPlayingInfoDidChangeNotification"),
            constant(mr, "kMRMediaRemoteNowPlayingApplicationIsPlayingDidChangeNotification",
                     @"kMRMediaRemoteNowPlayingApplicationIsPlayingDidChangeNotification"),
            constant(mr, "kMRMediaRemoteNowPlayingApplicationDidChangeNotification",
                     @"kMRMediaRemoteNowPlayingApplicationDidChangeNotification"),
        ]) {
            [center addObserverForName:name object:nil queue:NSOperationQueue.mainQueue
                            usingBlock:^(__unused NSNotification *note) { fetchSoon(); }];
        }
        readCommands();
        fetch();
    }
    CFRunLoopRun();
    exit(0);
}

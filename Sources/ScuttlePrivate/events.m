#import "events.h"
#import "query.h"
#import "skylight.h"

// Notify procs, as JankyBorders src/events.c registers them. Observed on 27.0: the handler gets
// (type, data, length, context); JankyBorders' fourth parameter is the context it passed in.
typedef void (*NotifyProc)(uint32_t type, void *data, size_t length, void *context);
extern CGError SLSRegisterNotifyProc(NotifyProc handler, uint32_t type, void *context);
extern CGError SLSRemoveNotifyProc(NotifyProc handler, uint32_t type, void *context);
extern CGError SLSRequestNotificationsForWindows(int cid, const uint32_t *windowIDs, int count);
extern CGError SLSGetWindowBounds(int cid, uint32_t wid, CGRect *frame);
extern CGError SLSWindowIsOrderedIn(int cid, uint32_t wid, uint8_t *orderedIn);
extern CFArrayRef SLSWindowIteratorGetCornerRadii(CFTypeRef iterator);

static const ScuttleEventKind kinds[] = {
    ScuttleEventWindowUpdate, ScuttleEventWindowClose, ScuttleEventWindowMove, ScuttleEventWindowResize,
    ScuttleEventWindowReorder, ScuttleEventWindowLevel, ScuttleEventWindowUnhide, ScuttleEventWindowHide,
    ScuttleEventWindowTitle, ScuttleEventWindowCreate, ScuttleEventWindowDestroy,
    ScuttleEventSpaceCreated, ScuttleEventSpaceDestroyed, ScuttleEventSpaceChange, ScuttleEventFrontApp,
};
static const int kind_count = sizeof(kinds) / sizeof(kinds[0]);

static ScuttleEventCallback event_callback = NULL;
static void *event_context = NULL;

static pid_t connection_pid(int cid)
{
    pid_t pid = 0;
    if (cid) SLSConnectionGetPID(cid, &pid);
    return pid > 0 ? pid : 0;  // -1 once the owner is gone
}

// JankyBorders is_own_window: window -> owning connection -> pid.
static pid_t window_pid(uint32_t wid)
{
    int owner = 0;
    if (SLSGetWindowOwner(scuttle_connection(), wid, &owner) != kCGErrorSuccess) return 0;
    return connection_pid(owner);
}

static void handler(uint32_t type, void *data, size_t length, void *context)
{
    ScuttleEvent event = { .kind = type };

    switch (type) {
    case ScuttleEventWindowCreate:
    case ScuttleEventWindowDestroy:
        // JankyBorders struct window_spawn_data: uint64 sid at 0, uint32 wid at 8 (12 bytes).
        if (length < 12) return;
        memcpy(&event.spaceID, data, sizeof(uint64_t));
        memcpy(&event.windowID, (uint8_t *)data + 8, sizeof(uint32_t));
        event.pid = window_pid(event.windowID);
        break;
    case ScuttleEventSpaceCreated:
    case ScuttleEventSpaceDestroyed:
        // yabai mission_control.c connection_handler 1327/1328: uint64 sid at 0.
        if (length < 8) return;
        memcpy(&event.spaceID, data, sizeof(uint64_t));
        break;
    case ScuttleEventSpaceChange:
        // JankyBorders space_handler ignores the payload; so do we.
        break;
    case ScuttleEventFrontApp:
        // 1508 carries no payload on 27.0; ask for the front app instead.
        event.pid = connection_pid(scuttle_front_connection());
        break;
    default:
        // JankyBorders window_modify_handler and yabai 804/808: uint32 wid at 0.
        if (length < 4) return;
        memcpy(&event.windowID, data, sizeof(uint32_t));
        // Moves, resizes and updates come on every frame of a drag or a glide, and the model knows the owner of the
        // windows it watches: asking for it is two round trips to the window server each time.
        if (type != ScuttleEventWindowMove && type != ScuttleEventWindowResize && type != ScuttleEventWindowUpdate) {
            event.pid = window_pid(event.windowID);
        }
        break;
    }

    if (event_callback) event_callback(event, event_context);
}

static void stop(void)
{
    for (int i = 0; i < kind_count; ++i) SLSRemoveNotifyProc(handler, kinds[i], NULL);
    event_callback = NULL;
    event_context = NULL;
}

bool scuttle_events_start(ScuttleEventCallback callback, void *context)
{
    event_callback = callback;
    event_context = context;
    for (int i = 0; i < kind_count; ++i) {
        if (SLSRegisterNotifyProc(handler, kinds[i], NULL) != kCGErrorSuccess) {
            fprintf(stderr, "events: SLSRegisterNotifyProc(%u) failed\n", kinds[i]);
            stop();
            return false;
        }
    }
    return true;
}

void scuttle_events_watch_windows(const uint32_t *windowIDs, int count)
{
    SLSRequestNotificationsForWindows(scuttle_connection(), windowIDs, count);
}

ScuttleWindowInfo scuttle_window_info(uint32_t windowID)
{
    int cid = scuttle_connection();
    ScuttleWindowInfo info = { .windowID = windowID };

    NSArray *windows = @[@(windowID)];
    CFTypeRef query = SLSWindowQueryWindows(cid, (__bridge CFArrayRef)windows, 1);
    if (!query) return info;
    CFTypeRef iterator = SLSWindowQueryResultCopyWindows(query);

    if (iterator && SLSWindowIteratorGetCount(iterator) > 0 && SLSWindowIteratorAdvance(iterator)) {
        info.exists = true;
        info.level = SLSWindowIteratorGetLevel(iterator);
        info.parentID = SLSWindowIteratorGetParentID(iterator);
        info.tags = SLSWindowIteratorGetTags(iterator);
        info.attributes = SLSWindowIteratorGetAttributes(iterator);
    }
    if (iterator) CFRelease(iterator);
    CFRelease(query);
    if (!info.exists) return info;

    uint8_t orderedIn = 0;
    SLSWindowIsOrderedIn(cid, windowID, &orderedIn);
    info.isOrderedIn = orderedIn;
    SLSGetWindowBounds(cid, windowID, &info.frame);
    info.pid = window_pid(windowID);

    info.isDocument = scuttle_is_document_kind(info.parentID, info.tags);
    info.isVisible = scuttle_is_visible(info.attributes, info.tags);
    info.isMinimized = scuttle_is_minimized(info.attributes, info.tags);
    return info;
}

// JankyBorders windows_window_create: the first entry of the radii array, released after.
int scuttle_window_corner_radius(uint32_t windowID)
{
    CFTypeRef query = SLSWindowQueryWindows(scuttle_connection(), (__bridge CFArrayRef)@[@(windowID)], 1);
    if (!query) return 0;
    CFTypeRef iterator = SLSWindowQueryResultCopyWindows(query);
    int radius = 0;
    if (iterator && SLSWindowIteratorAdvance(iterator)) {
        CFArrayRef radii = SLSWindowIteratorGetCornerRadii(iterator);
        if (radii && CFArrayGetCount(radii) > 0) {
            CFNumberGetValue(CFArrayGetValueAtIndex(radii, 0), kCFNumberIntType, &radius);
        }
        if (radii) CFRelease(radii);
    }
    if (iterator) CFRelease(iterator);
    CFRelease(query);
    return radius;
}

NSDictionary<NSNumber *, NSNumber *> *scuttle_window_alphas(NSArray<NSNumber *> *windowIDs)
{
    NSMutableDictionary *alphas = [NSMutableDictionary dictionary];
    if (windowIDs.count == 0) return alphas;
    CFTypeRef query = SLSWindowQueryWindows(scuttle_connection(), (__bridge CFArrayRef)windowIDs, (int)windowIDs.count);
    if (!query) return alphas;
    CFTypeRef iterator = SLSWindowQueryResultCopyWindows(query);
    while (iterator && SLSWindowIteratorAdvance(iterator)) {
        alphas[@(SLSWindowIteratorGetWindowID(iterator))] = @(SLSWindowIteratorGetAlpha(iterator));
    }
    if (iterator) CFRelease(iterator);
    CFRelease(query);
    return alphas;
}

extern void SLSWindowIteratorGetConstraints(CFTypeRef iterator, CGSize *minimum, CGSize *maximum, CGSize *tile);

NSDictionary<NSNumber *, NSArray<NSNumber *> *> *scuttle_window_size_limits(NSArray<NSNumber *> *windowIDs)
{
    NSMutableDictionary *limits = [NSMutableDictionary dictionary];
    if (windowIDs.count == 0) return limits;
    CFTypeRef query = SLSWindowQueryWindows(scuttle_connection(), (__bridge CFArrayRef)windowIDs, (int)windowIDs.count);
    if (!query) return limits;
    CFTypeRef iterator = SLSWindowQueryResultCopyWindows(query);
    while (iterator && SLSWindowIteratorAdvance(iterator)) {
        CGSize minimum = CGSizeZero, maximum = CGSizeZero, tile = CGSizeZero;
        SLSWindowIteratorGetConstraints(iterator, &minimum, &maximum, &tile);
        limits[@(SLSWindowIteratorGetWindowID(iterator))] = @[@(minimum.width), @(minimum.height), @(maximum.width), @(maximum.height)];
    }
    if (iterator) CFRelease(iterator);
    CFRelease(query);
    return limits;
}

CGRect scuttle_window_frame(uint32_t windowID)
{
    CGRect frame;
    return SLSGetWindowBounds(scuttle_connection(), windowID, &frame) == kCGErrorSuccess ? frame : CGRectNull;
}

NSArray<NSNumber *> *scuttle_all_window_ids(void)
{
    NSMutableOrderedSet *result = [NSMutableOrderedSet orderedSet];
    for (ScuttleDisplay *display in scuttle_displays()) {
        for (ScuttleSpace *space in display.spaces) {
            [result addObjectsFromArray:scuttle_space_window_ids(space.spaceID, true)];
        }
    }
    return result.array;
}

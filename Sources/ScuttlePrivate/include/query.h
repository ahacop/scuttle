#pragma once
#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>

NS_ASSUME_NONNULL_BEGIN

// SLSSpaceGetType values, as yabai reads them.
typedef NS_ENUM(int, ScuttleSpaceType) {
    ScuttleSpaceTypeUser = 0,
    ScuttleSpaceTypeSystem = 2,
    // The Dock's, holding a window for as long as its minimize or restore animation runs (seen on 27.2).
    ScuttleSpaceTypeMinimize = 3,
    ScuttleSpaceTypeFullscreen = 4,
};

@interface ScuttleSpace : NSObject
@property (nonatomic) uint64_t spaceID;
@property (nonatomic) ScuttleSpaceType type;
@property (nonatomic, readonly) BOOL isUser;
@property (nonatomic, readonly) BOOL isFullscreen;
@end

@interface ScuttleDisplay : NSObject
@property (nonatomic, copy) NSString *uuid;          // real display UUID, never "Main"
@property (nonatomic) CGDirectDisplayID displayID;
@property (nonatomic, copy) NSArray<ScuttleSpace *> *spaces;  // Mission Control order
@property (nonatomic) uint64_t currentSpaceID;
@end

int scuttle_connection(void);

// An image of a window without its shadow, at the screen's resolution, wherever the window is: a few milliseconds,
// where ScreenCaptureKit takes some 35. NULL if the window server gives none. Needs Screen Recording.
CGImageRef _Nullable scuttle_window_image(uint32_t wid) CF_RETURNS_RETAINED;

// Puts a window of scuttle's own in a Space of its own above the desktops, which the Dock's switch between
// desktops does not move.
void scuttle_raise_above_spaces(uint32_t wid);

// One entry per display, in SLSCopyManagedDisplaySpaces order.
NSArray<ScuttleDisplay *> *scuttle_displays(void);

// Each display's current Space, in SLSCopyManagedDisplaySpaces order. Cheaper than scuttle_displays:
// no UUID conversion and no per-Space type lookups.
NSArray<NSNumber *> *scuttle_current_space_ids(void);

uint64_t scuttle_current_space_id(CFStringRef displayUUID);

// First Space of the window (SLSCopySpacesForWindows selector 0x7), 0 if none.
uint64_t scuttle_window_space_id(uint32_t windowID);

// Window IDs on a Space, filtered like yabai space_window_list.
NSArray<NSNumber *> *scuttle_space_window_ids(uint64_t spaceID, bool includeMinimized);

// SLSSpaceGetType of any Space, including ones no display lists. A ScuttleSpaceType, or a value it does not name.
int scuttle_space_type(uint64_t spaceID);

// Makes scuttle the front process, as a user's own switch to it would. AppKit's activation is a request macOS
// declines for an app the user is not interacting with; this is not. False if the window server refused.
bool scuttle_make_self_front(void);

NS_ASSUME_NONNULL_END

#pragma once
#import <CoreGraphics/CoreGraphics.h>
#import <Foundation/Foundation.h>

// Posts Space movement as augmented Dock swipes, one per Space crossed, in a single batch that skips the
// intermediate redraws. Indices are 1-based and include full-screen Spaces. Refuses an unknown display; equal
// indices are a no-op. The entire movement is allocated before any input escapes, so false means nothing was
// posted. True confirms posting, not landing: observe the destination before posting again. If the cursor is
// elsewhere, warps to the display and pumps about 60 ms before restoring it.
bool scuttle_switch_to_space_index(int fromIndex, int toIndex, CFStringRef displayUUID);

// The same movement drawn: the Dock slides the Spaces across over about `seconds`, however many of them are
// crossed, instead of cutting to the destination. True once the slide has begun; the rest of it is
// posted from a background queue, and may fall short of the destination, which only observing the display tells.
// With `seconds` 0, this is scuttle_switch_to_space_index.
bool scuttle_slide_to_space_index(int fromIndex, int toIndex, CFStringRef displayUUID, double seconds);

// Real Dock swipes, for the trackpad swipe tap (Swipe.swift).

typedef NS_ENUM(int, ScuttleSwipePhase) {
    ScuttleSwipePhaseBegan = 1,
    ScuttleSwipePhaseChanged = 2,
    ScuttleSwipePhaseEnded = 4,
    ScuttleSwipePhaseCancelled = 8,
};

/// The events a tap needs to see the Dock swipe: Dock control events.
CGEventMask scuttle_dock_swipe_event_mask(void);
/// Reads a Dock swipe: its phase, whether it runs up and down (Mission Control and App Exposé) rather than sideways
/// (Spaces), and the way it heads: +1 toward what is right (a higher Space index) or below, -1 toward what is left
/// or above, 0 while it has not moved. False for any other event.
bool scuttle_read_dock_swipe(CGEventRef event, ScuttleSwipePhase *phase, bool *vertical, int *direction);
/// Whether this particular event originated in scuttle. Never consumes unrelated physical events.
bool scuttle_is_own_dock_swipe(CGEventRef event);

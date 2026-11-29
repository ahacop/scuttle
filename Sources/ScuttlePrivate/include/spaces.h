#pragma once
#import <Foundation/Foundation.h>

// Creates one user Space on the display through the bridged SLSBridgedSpaceCreateOperation.
// Returns 0, with the failure reason on stderr, if it could not.
uint64_t scuttle_create_space(CFStringRef displayUUID);

// Removes a Space through the bridged SLSBridgedSpaceDestroyOperation. Its windows go to the display's current
// Space. Asynchronous: returns once the request is sent; false, with the failure reason on stderr, if the request
// could not be sent.
bool scuttle_destroy_space(uint64_t spaceID);

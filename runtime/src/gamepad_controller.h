// The part of gamepad.h that deals in controllers, for Objective-C++.
#pragma once
#import <GameController/GameController.h>

#include "gamepad.h"

namespace gamepad {
// The game buttons a controller is holding down; also what the app's menus listen to.
uint32_t buttons_of(id<GCDevicePhysicalInputState> state);
// Stands in for GCController.current in tests.
extern GCController *test_controller;
}  // namespace gamepad

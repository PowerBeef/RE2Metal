// The game runtime as the Swift apps see it.
#import <Foundation/Foundation.h>
#import <GameController/GameController.h>
#import <QuartzCore/CAMetalLayer.h>

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, RE2Game) { RE2GameLeon, RE2GameClaire } NS_SWIFT_NAME(Game);

/// The buttons of the game's own gamepad (gamepad.h).
typedef NS_OPTIONS(uint32_t, RE2Pad) {
    RE2PadTarget = 0x0004,     // turn to the next enemy, while targeting
    RE2PadAim = 0x0008,        // raise the weapon
    RE2PadMap = 0x0010,
    RE2PadRun = 0x0040,        // run, cancel
    RE2PadAction = 0x0080,     // use, confirm, fire
    RE2PadOptions = 0x0100,    // the game's own option screen
    RE2PadInventory = 0x0800,  // Start on the title screen
    RE2PadUp = 0x1000, RE2PadRight = 0x2000, RE2PadDown = 0x4000, RE2PadLeft = 0x8000,
    RE2PadDash = 0x10000,      // run, without the cancel
} NS_SWIFT_NAME(PadButtons);

typedef NS_ENUM(int, RE2Source) { RE2SourceTouch, RE2SourceKeyboard, RE2SourceMouse } NS_SWIFT_NAME(PadSource);
typedef NS_ENUM(int, RE2Feedback) { RE2FeedbackShot, RE2FeedbackHurt } NS_SWIFT_NAME(GameFeedback);
/// What the buttons mean at the moment (gamepad.h). Menus: whenever the player does not move the character.
typedef NS_ENUM(int, RE2Situation) { RE2SituationMenus, RE2SituationWalking, RE2SituationArmed, RE2SituationTargeting } NS_SWIFT_NAME(GameSituation);

typedef struct {
    int scale;         // multiple of 320x240 to draw at, 0 = match the display
    BOOL smooth;       // filter textures
    BOOL stretch;      // ignore the 4:3 shape
    float brightness;  // 1 = as intended
    float volume;      // 0...1
} RE2Options NS_SWIFT_NAME(EngineOptions);

NS_SWIFT_NAME(Runtime)
@interface RE2Runtime : NSObject
/// Sets up Metal once per launch. Fails on hardware without Metal 4.
+ (BOOL)prepareWithLayer:(CAMetalLayer *)layer NS_SWIFT_NAME(prepare(layer:));
/// Runs a game on its own thread; `ended` is called on the main queue. One at a time.
+ (void)run:(RE2Game)game data:(NSURL *)data saves:(NSURL *)saves ended:(void (^)(int code))ended NS_SWIFT_NAME(run(_:data:saves:ended:));
/// Asks the game to close, as closing its window did.
+ (void)quit;
/// Stops clock, sound, movies and game thread; the last picture stays up.
+ (void)setPaused:(BOOL)paused;
/// Must be on while the app is in the background: iOS ends apps that use the GPU there.
+ (void)setSuspended:(BOOL)suspended;
/// What touch, mouse or the app's own keys hold down. Controllers need no such call:
/// the game reads them itself, at the moment it wants to know.
+ (void)hold:(RE2Pad)buttons from:(RE2Source)source NS_SWIFT_NAME(hold(_:from:));
/// What a controller in this state holds down.
+ (RE2Pad)buttonsOf:(id<GCDevicePhysicalInputState>)state NS_SWIFT_NAME(buttons(of:));
/// Eight directions from a stick, `y` pointing up.
+ (RE2Pad)directionsAtX:(float)x y:(float)y NS_SWIFT_NAME(directions(x:y:));
#if TARGET_OS_OSX
/// A key as the game's own key configuration knows it, by its Windows code.
+ (void)setKey:(uint8_t)code down:(BOOL)down;
#endif
/// Called on the main queue when the player should feel something.
+ (void)setFeedback:(void (^)(RE2Feedback what, float strength))feedback NS_SWIFT_NAME(setFeedback(_:));
/// Whether the game aims by itself in Original Mode too (gamepad.h). May change during play.
+ (void)setAutoAim:(BOOL)on NS_SWIFT_NAME(setAutoAim(_:));
/// Whether the stick points where the character should go on the screen, instead of turning it (gamepad.h). May change during play.
+ (void)setModernControls:(BOOL)on NS_SWIFT_NAME(setModernControls(_:));
/// Where the stick drawn for touch points, `y` up. Its directions are held as well.
+ (void)pointAtX:(float)x y:(float)y NS_SWIFT_NAME(point(x:y:));
/// Called on the main queue when the buttons start to mean something else.
+ (void)setSituation:(void (^)(RE2Situation now))situation NS_SWIFT_NAME(setSituation(_:));
+ (void)apply:(RE2Options)options;
/// The size to draw at, in pixels.
+ (void)resizeTo:(CGSize)pixels NS_SWIFT_NAME(resize(to:));
/// Saves the next frame as PNG.
+ (void)saveScreenshotTo:(NSURL *)file NS_SWIFT_NAME(saveScreenshot(to:));
@property(class, readonly) double frameRate;
@end

NS_ASSUME_NONNULL_END

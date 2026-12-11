// Puts the mouse pointer back in the middle of the built-in display (after a race run left it on the test screen).
import CoreGraphics
let b = CGDisplayBounds(CGMainDisplayID())
CGWarpMouseCursorPosition(CGPoint(x: b.midX, y: b.midY))

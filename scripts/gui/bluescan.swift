// bluescan: looks for the system's blue in pictures of Jämmer's windows, where the app's own turquoise (#2ef2d8,
// AccentColor) belongs. A control that has fallen back to the system accent (a default button, a focus ring, a
// selection, a slider, a checkbox, a link) is drawn in macOS's blue: #007AFF in light, #0A84FF in dark, the focus ring
// and a list's selection a little deeper.
//
//   bluescan [--most N] [--hue LO-HI] [--except X,Y,W,H …] picture.png …
//
// --hue looks for another colour instead: 280-320 is the system's purple, which a test copy is given as its system
// accent (-AppleAccentColor 5, the argument domain; the Mac's setting is never touched), so that whatever still follows
// the user's accent instead of Jämmer's shows. --except leaves out rectangles (in the picture's pixels, from its top
// left): the focused control's focus ring and text selection, which keep the user's colour (accessibility, Apple's line).
//
// For each picture it counts the pixels whose hue is that blue's (200°–228°), strongly coloured and not dark, and says
// where they are. Exit 1 when a picture has more than N of them (default 60: a few edge pixels of other colours mixed
// in anti-aliasing may land in the range, and macOS's own folder icon in a save panel is about 45; one control in the
// system's colour is hundreds).
import CoreGraphics
import Foundation
import ImageIO

var most = 60
var hue = (lo: 200.0, hi: 228.0)
var except: [(x: Int, y: Int, w: Int, h: Int)] = []
var files: [String] = []
var args = CommandLine.arguments.dropFirst()
while let a = args.first {
    args = args.dropFirst()
    if a == "--most", let n = args.first.flatMap({ Int($0) }) { most = n; args = args.dropFirst() }
    else if a == "--hue", let r = args.first?.split(separator: "-").compactMap({ Double($0) }), r.count == 2 { hue = (r[0], r[1]); args = args.dropFirst() }
    else if a == "--except", let r = args.first?.split(separator: ",").compactMap({ Int($0) }), r.count == 4 { except.append((r[0], r[1], r[2], r[3])); args = args.dropFirst() }
    else { files.append(a) }
}
guard !files.isEmpty else { print("usage: bluescan [--most N] [--hue LO-HI] [--except X,Y,W,H …] picture.png …"); exit(2) }

/// True for the colour looked for: its hue in the range, saturation at least 0.45, value at least 0.45.
func isLookedFor(_ r: UInt8, _ g: UInt8, _ b: UInt8) -> Bool {
    let rf = Double(r) / 255, gf = Double(g) / 255, bf = Double(b) / 255
    let mx = max(rf, gf, bf), mn = min(rf, gf, bf), d = mx - mn
    guard mx >= 0.45, d > 0, d / mx >= 0.45 else { return false }
    var h: Double
    if mx == rf { h = 60 * ((gf - bf) / d) } else if mx == gf { h = 60 * ((bf - rf) / d) + 120 } else { h = 60 * ((rf - gf) / d) + 240 }
    if h < 0 { h += 360 }
    return h >= hue.lo && h <= hue.hi
}
func excepted(_ x: Int, _ y: Int) -> Bool { except.contains { x >= $0.x && x < $0.x + $0.w && y >= $0.y && y < $0.y + $0.h } }

var failed = false
for path in files {
    guard let src = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil),
          let image = CGImageSourceCreateImageAtIndex(src, 0, nil) else { print("\(path): can't be read"); failed = true; continue }
    let w = image.width, h = image.height
    var data = [UInt8](repeating: 0, count: w * h * 4)
    let space = CGColorSpace(name: CGColorSpace.sRGB)!
    guard let ctx = CGContext(data: &data, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: space,
                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { print("\(path): no context"); failed = true; continue }
    ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
    var count = 0, x0 = w, y0 = h, x1 = -1, y1 = -1
    for y in 0..<h {
        for x in 0..<w {
            let i = (y * w + x) * 4
            guard data[i + 3] > 200, isLookedFor(data[i], data[i + 1], data[i + 2]), !excepted(x, y) else { continue }
            count += 1
            x0 = min(x0, x); x1 = max(x1, x); y0 = min(y0, y); y1 = max(y1, y)
        }
    }
    let name = (path as NSString).lastPathComponent
    if count > most {
        failed = true
        print("\(name): \(count) pixels of hue \(Int(hue.lo))°–\(Int(hue.hi))°, within x \(x0)–\(x1), y \(y0)–\(y1) (of \(w)×\(h))")
    } else {
        print("\(name): none (\(count) at most anti-aliasing)")
    }
}
exit(failed ? 1 : 0)

// bluescan: looks for the system's blue in pictures of Jämmer's windows, where the app's own turquoise (#2ef2d8,
// AccentColor) belongs. A control that has fallen back to the system accent (a default button, a focus ring, a
// selection, a slider, a checkbox, a link) is drawn in macOS's blue: #007AFF in light, #0A84FF in dark, the focus ring
// and a list's selection a little deeper.
//
//   bluescan [--most N] picture.png …
//
// For each picture it counts the pixels whose hue is that blue's (200°–228°), strongly coloured and not dark, and says
// where they are. Exit 1 when a picture has more than N of them (default 40: a few edge pixels of other colours mixed
// in anti-aliasing may land in the range; one control in blue is hundreds).
import CoreGraphics
import Foundation
import ImageIO

var most = 40
var files: [String] = []
var args = CommandLine.arguments.dropFirst()
while let a = args.first {
    args = args.dropFirst()
    if a == "--most", let n = args.first.flatMap({ Int($0) }) { most = n; args = args.dropFirst() } else { files.append(a) }
}
guard !files.isEmpty else { print("usage: bluescan [--most N] picture.png …"); exit(2) }

/// True for the system's blue: hue 200°–228°, saturation at least 0.55, value at least 0.45.
func isSystemBlue(_ r: UInt8, _ g: UInt8, _ b: UInt8) -> Bool {
    let rf = Double(r) / 255, gf = Double(g) / 255, bf = Double(b) / 255
    let mx = max(rf, gf, bf), mn = min(rf, gf, bf), d = mx - mn
    guard mx >= 0.45, mx > 0, d / mx >= 0.55, mx == bf else { return false }
    var h = 60 * ((rf - gf) / d) + 240
    if h < 0 { h += 360 }
    return h >= 200 && h <= 228
}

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
            guard data[i + 3] > 200, isSystemBlue(data[i], data[i + 1], data[i + 2]) else { continue }
            count += 1
            x0 = min(x0, x); x1 = max(x1, x); y0 = min(y0, y); y1 = max(y1, y)
        }
    }
    let name = (path as NSString).lastPathComponent
    if count > most {
        failed = true
        print("\(name): \(count) pixels of the system's blue, within x \(x0)–\(x1), y \(y0)–\(y1) (of \(w)×\(h))")
    } else {
        print("\(name): none (\(count) at most anti-aliasing)")
    }
}
exit(failed ? 1 : 0)

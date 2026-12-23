// Render the KOdex book and microphone at macOS icon resolutions.
import CoreGraphics
import Foundation
import ImageIO

// ICNS chunks carry a four-byte type and a big-endian size including the header.
func chunk(_ kind: String, _ data: Data) -> Data {
    var length = UInt32(data.count + 8).bigEndian
    return Data(kind.utf8) + withUnsafeBytes(of: &length) { Data($0) } + data
}

func makeIcon(at path: URL) throws {
    var icon = Data()
    let types = [16:["icp4","ic11"], 32:["icp5","ic12"], 128:["ic07","ic13"],
                 256:["ic08","ic14"], 512:["ic09","ic10"]]
    let colorSpace = CGColorSpaceCreateDeviceRGB()
    for size in [16, 32, 128, 256, 512] {
        for scale in [1, 2] {
            let n = size * scale
            let c = CGContext(data: nil, width: n, height: n, bitsPerComponent: 8, bytesPerRow: 0,
                              space: colorSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            c.scaleBy(x: CGFloat(n)/1024, y: CGFloat(n)/1024)
            let shape = CGPath(roundedRect: CGRect(x: 82, y: 82, width: 860, height: 860),
                               cornerWidth: 200, cornerHeight: 200, transform: nil)
            c.addPath(shape)
            c.clip()
            let gradient = CGGradient(colorSpace: colorSpace, colorComponents: [
                0.03,0.11,0.21,1, 0.08,0.37,0.43,1
            ], locations: [0,1], count: 2)!
            c.drawLinearGradient(gradient, start: CGPoint(x: 512, y: 82), end: CGPoint(x: 512,y: 942), options: [])
            c.translateBy(x: 176, y: 260)
            c.scaleBy(x: 28, y: 28)
            BookMic.draw(in: c, page: CGColor(gray: 1, alpha: 1),
                         mic: CGColor(red: 0.49, green: 0.96, blue: 0.83, alpha: 1))
            let png = NSMutableData()
            let dest = CGImageDestinationCreateWithData(png, "public.png" as CFString, 1, nil)!
            CGImageDestinationAddImage(dest, c.makeImage()!, nil)
            guard CGImageDestinationFinalize(dest) else { throw CocoaError(.fileWriteUnknown) }
            icon.append(chunk(types[size]![scale-1], png as Data))
        }
    }
    try chunk("icns", icon).write(to: path)
}

@main enum IconBuilder {
    static func main() throws {
        try makeIcon(at: URL(fileURLWithPath: CommandLine.arguments[1]))
    }
}

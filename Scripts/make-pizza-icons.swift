// SPDX-License-Identifier: MPL-2.0
// Generates original, resolution-independent Pizza artwork for Finder and the menu bar.
import CoreGraphics
import ImageIO
import Foundation
import UniformTypeIdentifiers

let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
func color(_ hex: UInt32, alpha: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat((hex >> 16) & 255) / 255, green: CGFloat((hex >> 8) & 255) / 255,
            blue: CGFloat(hex & 255) / 255, alpha: alpha)
}
func path(_ body: (CGMutablePath) -> Void) -> CGPath {
    let p = CGMutablePath(); body(p); return p
}
func fill(_ c: CGContext, _ p: CGPath, _ shade: UInt32) {
    c.setFillColor(color(shade)); c.addPath(p); c.fillPath()
}
func gradient(_ c: CGContext, _ p: CGPath, _ top: UInt32, _ bottom: UInt32, _ start: CGPoint, _ end: CGPoint) {
    c.saveGState(); c.addPath(p); c.clip()
    let g = CGGradient(colorsSpace: colorSpace, colors: [color(top), color(bottom)] as CFArray, locations: [0, 1])!
    c.drawLinearGradient(g, start: start, end: end, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    c.restoreGState()
}
func ellipse(_ x: CGFloat, _ y: CGFloat, _ r: CGFloat) -> CGPath {
    CGPath(ellipseIn: CGRect(x: x-r, y: y-r, width: r*2, height:r*2), transform:nil)
}
func render(_ size: Int, _ canvas: CGFloat, _ draw: (CGContext) -> Void) -> CGImage {
    let c = CGContext(data:nil, width:size, height:size, bitsPerComponent:8, bytesPerRow:size*4,
                      space:colorSpace, bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue)!
    c.translateBy(x:0,y:CGFloat(size)); c.scaleBy(x:CGFloat(size)/canvas,y:-CGFloat(size)/canvas)
    c.setShouldAntialias(true)
    draw(c)
    return c.makeImage()!
}
func write(_ image: CGImage, _ url: URL) {
    let d = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(d,image,nil)
    precondition(CGImageDestinationFinalize(d))
}
let sourceURL = URL(fileURLWithPath:"Resources/PizzaSlice.png")
guard let input = CGImageSourceCreateWithURL(sourceURL as CFURL,nil),
      let slice = CGImageSourceCreateImageAtIndex(input,0,nil) else {
    fatalError("Missing PizzaSlice.png")
}
func appArtwork(_ c: CGContext) {
    let bg = CGPath(roundedRect:CGRect(x:60,y:60,width:904,height:904),cornerWidth:210,cornerHeight:210,transform:nil)
    c.saveGState()
    c.setShadow(offset:CGSize(width:0,height:-10),blur:22,color:color(0x42140B,alpha:0.28))
    fill(c,bg,0x9C3126); c.restoreGState()
    gradient(c,bg,0xE96D49,0x9B2C24,CGPoint(x:220,y:70),CGPoint(x:780,y:970))
    c.saveGState(); c.addPath(bg); c.clip()
    let glow = CGGradient(colorsSpace:colorSpace,colors:[color(0xFFBA79,alpha:0.42),color(0xFFBA79,alpha:0)] as CFArray,locations:[0,1])!
    c.drawRadialGradient(glow,startCenter:CGPoint(x:245,y:140),startRadius:0,endCenter:CGPoint(x:245,y:140),endRadius:650,options:[.drawsAfterEndLocation])
    c.restoreGState()
    c.setStrokeColor(color(0xFFFFFF,alpha:0.28)); c.setLineWidth(3); c.addPath(bg); c.strokePath()
    c.saveGState()
    c.setShadow(offset: CGSize(width:0,height:-13), blur:22, color:color(0x451205,alpha:0.4))
    c.translateBy(x:0,y:1024)
    c.scaleBy(x:1,y:-1)
    c.interpolationQuality = .high
    c.draw(slice,in:CGRect(x:121,y:121,width:782,height:782))
    c.restoreGState()
}
let args = CommandLine.arguments
precondition(args.count == 3)
let staging = URL(fileURLWithPath:args[1],isDirectory:true)
let resources = URL(fileURLWithPath:args[2],isDirectory:true)
write(render(128,128) { c in
    c.interpolationQuality = .high
    c.translateBy(x:0,y:128)
    c.scaleBy(x:1,y:-1)
    c.draw(slice,in:CGRect(x:0,y:0,width:128,height:128))
}, resources.appendingPathComponent("PizzaSlice.png"))
let iconset = staging.appendingPathComponent("Pizza.iconset",isDirectory:true)
try FileManager.default.createDirectory(at:iconset,withIntermediateDirectories:true)
for size in [16,32,128,256,512] {
    for scale in [1,2] {
        let name = "icon_\(size)x\(size)" + (scale == 2 ? "@2x" : "") + ".png"
        write(render(size*scale,1024,appArtwork),iconset.appendingPathComponent(name))
    }
}
// ICNS supports PNG-encoded images. Encode the standard resolution blocks
// directly so packaging doesn't depend on iconutil's background services.
func bigEndian(_ value: Int) -> Data {
    var word = UInt32(value).bigEndian
    return withUnsafeBytes(of: &word) { Data($0) }
}
let entries = [
    ("icp4", "icon_16x16.png"), ("icp5", "icon_32x32.png"),
    ("icp6", "icon_32x32@2x.png"), ("ic07", "icon_128x128.png"),
    ("ic08", "icon_256x256.png"), ("ic09", "icon_512x512.png"),
    ("ic10", "icon_512x512@2x.png"), ("ic11", "icon_16x16@2x.png"),
    ("ic12", "icon_32x32@2x.png"), ("ic13", "icon_128x128@2x.png"),
    ("ic14", "icon_256x256@2x.png")
]
var payload = Data()
for (type, name) in entries {
    let image = try Data(contentsOf: iconset.appendingPathComponent(name))
    payload.append(Data(type.utf8))
    payload.append(bigEndian(image.count + 8))
    payload.append(image)
}
var icns = Data("icns".utf8)
icns.append(bigEndian(payload.count + 8))
icns.append(payload)
let iconURL = resources.appendingPathComponent("Pizza.icns")
try icns.write(to: iconURL)
guard let source = CGImageSourceCreateWithURL(iconURL as CFURL, nil),
      CGImageSourceGetCount(source) > 0,
      CGImageSourceCreateImageAtIndex(source, 0, nil) != nil else {
    fatalError("Generated ICNS did not decode")
}

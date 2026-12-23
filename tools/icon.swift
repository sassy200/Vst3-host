// Draws the app icon from the traced M2M logo: swift tools/icon.swift out.png
import Foundation
import CoreGraphics
import ImageIO

let shapes = [
  "876,434 851,463 784,559 745,608 732,494 727,469 720,449 723,443 718,436 708,434 685,443 634,471 609,489 587,512 574,536 570,564 578,571 589,568 599,540 615,521 652,495 674,484 676,485 662,517 635,599 607,660 590,684 570,704 551,715 517,724 514,729 517,740 522,743 530,743 564,735 594,717 616,695 635,667 655,627 704,492 714,625 720,648 727,655 735,656 769,628 802,586 826,549 829,548 814,606 805,657 803,678 805,719 812,740 827,755 842,760 863,756 876,736 876,723 853,734 840,733 832,718 831,682 834,657 847,596 876,504",
  "272,165 238,191 209,218 184,246 178,260 175,289 184,297 193,297 200,291 205,271 211,259 232,235 267,210 301,192 303,193 287,230 257,322 234,378 217,409 198,435 178,455 158,468 158,498 181,489 205,473 230,448 251,418 284,351 338,202 348,355 356,389 368,400 377,399 390,390 421,360 450,323 485,270 488,269 471,334 459,404 424,438 392,483 439,515 466,474 494,447 508,441 519,441 530,448 535,460 535,476 528,496 493,555 451,608 394,664 413,703 416,704 467,689 503,683 562,682 584,684 590,632 572,629 497,631 523,600 558,550 581,507 591,475 590,451 585,432 576,415 563,401 546,391 533,387 498,386 508,340 508,177 431,286 386,342 372,210 366,178 357,150 360,146 358,138 350,132 341,132 307,146"
]

let space = CGColorSpaceCreateDeviceRGB()
func rgb(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat) -> CGColor { CGColor(colorSpace: space, components: [r / 255, g / 255, b / 255, 1])! }
let ctx = CGContext(data: nil, width: 1024, height: 1024, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                    bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
ctx.translateBy(x: 0, y: 1024)
ctx.scaleBy(x: 1, y: -1)

let background = CGGradient(colorsSpace: space, colors: [rgb(20, 88, 190), rgb(6, 14, 40)] as CFArray, locations: [0, 1])!
ctx.drawLinearGradient(background, start: .zero, end: CGPoint(x: 1024, y: 1024), options: [])

let letters = CGMutablePath()
for shape in shapes {
    let points = shape.split(separator: " ").map { pair -> CGPoint in
        let v = pair.split(separator: ",").map { Double($0)! }
        return CGPoint(x: v[0], y: v[1])
    }
    letters.addLines(between: points)
    letters.closeSubpath()
}
// Extrusion first, then the white face.
for i in stride(from: 34, through: 1, by: -1) {
    let g = CGFloat(170 - 3 * i)
    ctx.saveGState()
    ctx.translateBy(x: CGFloat(-i) / 3, y: CGFloat(i))
    ctx.addPath(letters)
    ctx.setFillColor(rgb(g - 10, g, g + 30))
    ctx.fillPath()
    ctx.restoreGState()
}
ctx.addPath(letters)
ctx.setFillColor(rgb(255, 255, 255))
ctx.fillPath()

// A waveform underneath, in the app's accent colour.
ctx.setStrokeColor(rgb(64, 199, 217))
ctx.setLineWidth(12)
ctx.setLineCap(.round)
for k in 0..<37 {
    let h = 14 + 86 * abs(sin(Double(k) * 0.55)) * sin(Double.pi * (Double(k) + 0.5) / 37)
    let x = 104 + Double(k) * 22.7
    ctx.move(to: CGPoint(x: x, y: 890 - h / 2))
    ctx.addLine(to: CGPoint(x: x, y: 890 + h / 2))
}
ctx.strokePath()

let url = URL(fileURLWithPath: CommandLine.arguments[1]) as CFURL
let file = CGImageDestinationCreateWithURL(url, "public.png" as CFString, 1, nil)!
CGImageDestinationAddImage(file, ctx.makeImage()!, nil)
if !CGImageDestinationFinalize(file) { exit(1) }

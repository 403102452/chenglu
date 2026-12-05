import AppKit

let destination = URL(fileURLWithPath: CommandLine.arguments[1])
try FileManager.default.createDirectory(at:destination,withIntermediateDirectories:true)
func draw(_ pixels:Int)->Data {
    let bitmap=NSBitmapImageRep(bitmapDataPlanes:nil,pixelsWide:pixels,pixelsHigh:pixels,bitsPerSample:8,samplesPerPixel:4,hasAlpha:true,isPlanar:false,colorSpaceName:.deviceRGB,bytesPerRow:0,bitsPerPixel:0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current=NSGraphicsContext(bitmapImageRep:bitmap)
    let ctx=NSGraphicsContext.current!.cgContext
    ctx.scaleBy(x:CGFloat(pixels)/1024,y:CGFloat(pixels)/1024)
    let body=NSBezierPath(roundedRect:NSRect(x:70,y:70,width:884,height:884),xRadius:202,yRadius:202)
    NSColor(red:0.09,green:0.32,blue:0.32,alpha:1).setFill();body.fill()
    // A continuous route with a clear destination. No external artwork.
    let route=NSBezierPath();route.move(to:NSPoint(x:300,y:290));route.line(to:NSPoint(x:300,y:570))
    route.curve(to:NSPoint(x:465,y:735),controlPoint1:NSPoint(x:300,y:675),controlPoint2:NSPoint(x:360,y:735))
    route.line(to:NSPoint(x:725,y:735))
    route.lineWidth=86;route.lineCapStyle = .round;route.lineJoinStyle = .round
    NSColor(red:0.93,green:0.96,blue:0.91,alpha:1).setStroke();route.stroke()
    let second=NSBezierPath();second.move(to:NSPoint(x:530,y:290));second.line(to:NSPoint(x:530,y:445))
    second.curve(to:NSPoint(x:685,y:600),controlPoint1:NSPoint(x:530,y:550),controlPoint2:NSPoint(x:590,y:600))
    second.lineWidth=40;second.lineCapStyle = .round
    NSColor(red:0.49,green:0.77,blue:0.68,alpha:1).setStroke();second.stroke()
    NSColor(red:0.49,green:0.77,blue:0.68,alpha:1).setFill()
    NSBezierPath(ovalIn:NSRect(x:247,y:225,width:106,height:106)).fill()
    NSGraphicsContext.restoreGraphicsState()
    return bitmap.representation(using:.png,properties:[:])!
}
for size in [16,32,128,256,512] {
    try draw(size).write(to:destination.appendingPathComponent("icon_\(size)x\(size).png"))
    try draw(size*2).write(to:destination.appendingPathComponent("icon_\(size)x\(size)@2x.png"))
}

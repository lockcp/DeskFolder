import CoreGraphics
import ImageIO
import Foundation
let path=CommandLine.arguments[1]
for n in [16,32,128,256,512] {
 for scale in [1,2] {
 let size=n*scale
 let space=CGColorSpaceCreateDeviceRGB()
 let c=CGContext(data:nil,width:size,height:size,bitsPerComponent:8,bytesPerRow:0,space:space,bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue)!
 c.scaleBy(x:CGFloat(size)/1024,y:CGFloat(size)/1024)
 func rect(_ x:Int,_ y:Int,_ w:Int,_ h:Int,_ r:Int)->CGPath {CGPath(roundedRect:CGRect(x:x,y:y,width:w,height:h),cornerWidth:CGFloat(r),cornerHeight:CGFloat(r),transform:nil)}
 c.addPath(rect(72,72,880,880,204)); c.clip()
 let g=CGGradient(colorsSpace:space,colors:[CGColor(red:0.36,green:0.25,blue:0.56,alpha:1),CGColor(red:0.741,green:0.576,blue:0.976,alpha:1)] as CFArray,locations:nil)!
 c.drawLinearGradient(g,start:CGPoint(x:250,y:100),end:CGPoint(x:760,y:920),options:[.drawsBeforeStartLocation,.drawsAfterEndLocation])
 for (y,a) in [(260,0.35),(368,0.64),(476,1.0)] {
 c.saveGState();c.translateBy(x:512,y:CGFloat(y+100));c.scaleBy(x:1,y:0.54);c.rotate(by:.pi/4)
 c.setFillColor(red:0.95,green:0.90,blue:1,alpha:a);c.addPath(rect(-237,-237,474,474,61));c.fillPath();c.restoreGState()
 }
 let url=URL(fileURLWithPath:path+"/icon_\(n)x\(n)"+(scale==2 ? "@2x":"")+".png")
 let out=CGImageDestinationCreateWithURL(url as CFURL,"public.png" as CFString,1,nil)!
 CGImageDestinationAddImage(out,c.makeImage()!,nil);precondition(CGImageDestinationFinalize(out))
 }
}

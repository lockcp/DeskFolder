import AppKit
@main struct CanvasResizeRegression {
    @MainActor static func main() {
        var checks=0
        for size in [(1440,827),(1512,949),(1280,707),(2560,1423),(1024,592),(490,132)] {
            let work=NSRect(x:12,y:10,width:size.0-24,height:size.1-20)
            for values in [[0.0,1,1],[0.21,0.52,0.73,0.11],[0.65,0.35,0.6,0.4],[0.075,0.78,0.83,0.16],[0.5,0.237,0.334,0.373]] {
                let original=CanvasView.restoredPanel(values,within:work)
                for horizontal in -1...1 {
                    for vertical in -1...1 where horizontal != 0 || vertical != 0 {
                        for delta in [-3000.0,-80.5,-1.5,-0.5,0,0.5,1.5,80.5,3000] {
                            let live=CanvasView.resizedPanel(from:original,within:work,delta:NSPoint(x:delta,y:-delta),side:horizontal,top:vertical<0,bottom:vertical>0)
                            precondition(work.contains(live))
                            if horizontal>=0 {precondition(live.minX==original.minX)}
                            if horizontal<=0 {precondition(live.maxX==original.maxX)}
                            if vertical>=0 {precondition(live.minY==original.minY)}
                            if vertical<=0 {precondition(live.maxY==original.maxY)}
                            for offset in [NSPoint.zero,NSPoint(x:-1728,y:53),NSPoint(x:73,y:-900)] {
                                let screen=NSRect(origin:offset,size:NSSize(width:size.0,height:size.1))
                                let oldWindow=CanvasView.windowRect(for:original,in:screen)
                                let window=CanvasView.windowRect(for:live,in:screen)
                                precondition(CanvasView.listRect(for:window,in:screen)==live)
                                precondition(screen.contains(window))
                                if horizontal>=0 {precondition(window.minX==oldWindow.minX)}
                                if horizontal<=0 {precondition(window.maxX==oldWindow.maxX)}
                                if vertical>=0 {precondition(window.maxY==oldWindow.maxY)}
                                if vertical<=0 {precondition(window.minY==oldWindow.minY)}
                            }
                            var released=live
                            for _ in 0..<50 {
                                let saved=CanvasView.panelRatios(released,within:work)
                                released=CanvasView.restoredPanel(saved,within:work)
                                precondition(released==live,"release changed geometry")
                            }
                            checks+=1
                        }
                    }
                }
            }
        }
        print("Valid resize cases: \(checks), 50 persistence round trips each")
    }
}

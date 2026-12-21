import AppKit
import Darwin

private final class CanvasNameEditor: NSTextView {
    var finish:((Bool)->Void)?
    override func insertNewline(_ sender:Any?) {finish?(true)}
    override func insertNewlineIgnoringFieldEditor(_ sender:Any?) {finish?(true)}
    override func insertTab(_ sender:Any?) {finish?(true)}
    override func cancelOperation(_ sender:Any?) {finish?(false)}
    override func performKeyEquivalent(with e:NSEvent)->Bool {
        if e.modifierFlags.contains(.command) {
            switch e.charactersIgnoringModifiers?.lowercased() {
            case "x":cut(nil);return true
            case "c":copy(nil);return true
            case "v":pasteAsPlainText(nil);return true
            case "a":selectAll(nil);return true
            default:break
            }
        }
        return super.performKeyEquivalent(with:e)
    }
    override func resignFirstResponder()->Bool {
        let ok=super.resignFirstResponder()
        if ok { DispatchQueue.main.async { [weak self] in
            guard let self=self,self.window?.firstResponder !== self else{return}
            self.finish?(true)
        } }
        return ok
    }
}
final class CanvasView: NSView, NSDraggingSource {
    private var editor:CanvasNameEditor?
    private var editingURL:URL?
    private var keyboardItem:URL?
    private var renameCandidate:URL?
    private var renameTimer:Timer?
    private func cancelPendingRename(){
        renameCandidate=nil
        renameTimer?.invalidate()
        renameTimer=nil
    }
    private func scheduleRename(_ url:URL){
        cancelPendingRename()
        renameTimer=Timer.scheduledTimer(withTimeInterval:NSEvent.doubleClickInterval+0.06,repeats:false) { [weak self] timer in
            guard let self=self,self.renameTimer===timer else{return}
            self.renameTimer=nil
            guard self.selection==[url],self.editor==nil,self.pressed==nil,
                  self.window?.firstResponder===self,
                  self.window?.isVisible==true,self.rects[url] != nil,
                  NSEvent.pressedMouseButtons==0 else{return}
            self.dropLog("rename delayed click")
            self.renameItem()
        }
    }
    override func resignFirstResponder()->Bool {
        cancelPendingRename()
        return super.resignFirstResponder()
    }
    private func nameRect(_ rect:NSRect)->NSRect {
        if isListMode {
            let xs=columns
            let slot=visibleColumns.firstIndex(of:0) ?? 0
            let x=treeIconX(rect)+22
            return NSRect(x:x,y:rect.minY+1,width:max(30,xs[slot+1]-x-5),height:24)
        }
        return NSRect(x:rect.minX+1,y:rect.minY+size+5,width:rect.width-2,height:24)
    }
    private func nameHit(_ point:NSPoint,in rect:NSRect)->Bool {
        let area=isListMode ? nameRect(rect) : NSRect(x:rect.minX,y:rect.minY+size+4,width:rect.width,height:rect.height-size-4)
        return area.contains(point)
    }
    private func updateEditor(){
        guard let u=editingURL,let field=editor else{return}
        guard let r=rects[u], !isListMode || listContent.intersects(nameRect(r)) else {dropLog("rename hidden by layout");endRename(false);return}
        let frame=nameRect(r)
        if frame != field.frame {field.frame=frame}
    }
    private func showItem(_ u:URL){
        guard let i=urls.firstIndex(of:u) else{return}
        if isListMode {
            let y=CGFloat(i)*rowHeight
            scrollY=max(y+rowHeight-listContent.height,min(scrollY,y))
        } else {page=i/capacity}
        arrange()
    }
    @objc private func renameItem(){
        cancelPendingRename()
        guard selection.count==1,let u=chosen.first,editor==nil else {dropLog("rename no single item or editor active");return}
        dropLog("rename requested")
        DispatchQueue.main.async { [weak self] in
            guard let self=self,self.selection==[u],self.editor==nil else{return}
            self.showItem(u)
            guard let r=self.rects[u],let host=self.window else {self.dropLog("rename no frame");return}
            let field=CanvasNameEditor(frame:self.nameRect(r))
            field.isEditable=true; field.isSelectable=true; field.isRichText=false
            field.allowsUndo=true;field.isAutomaticQuoteSubstitutionEnabled=false
            field.isAutomaticDashSubstitutionEnabled=false;field.isAutomaticSpellingCorrectionEnabled=false
            field.font = .systemFont(ofSize:13);field.textColor = .textColor
            field.drawsBackground=true;field.backgroundColor = .textBackgroundColor
            field.wantsLayer=true;field.layer?.cornerRadius=5
            field.layer?.borderColor=NSColor.controlAccentColor.cgColor;field.layer?.borderWidth=1.5
            field.textContainerInset=NSSize(width:2,height:4)
            field.isVerticallyResizable=false;field.isHorizontallyResizable=false
            field.textContainer?.widthTracksTextView=false
            field.textContainer?.containerSize=NSSize(width:100000,height:24)
            field.string=u.lastPathComponent
            field.finish={ [weak self,weak field] commit in
                guard let self=self,let field=field,field===self.editor else{return}
                self.endRename(commit,restore:self.window?.firstResponder===field)
            }
            self.editor=field;self.editingURL=u
            self.addSubview(field,positioned:.above,relativeTo:nil);self.needsDisplay=true
            NSApp.activate(ignoringOtherApps:true);host.makeKey()
            guard host.makeFirstResponder(field),host.firstResponder===field else {
                self.dropLog("rename failed first responder");self.endRename(false)
                self.showFileMessage("编辑框未取得焦点，请重新选择项目");return
            }
            let name=u.lastPathComponent as NSString
            let stem=u.hasDirectoryPath ? name as String : name.deletingPathExtension
            field.setSelectedRange(NSRange(location:0,length:(stem as NSString).length))
            self.dropLog("rename editor ready")
        }
    }
    private func endRename(_ commit:Bool,restore:Bool=true){
        guard let field=editor,let u=editingURL else{return}
        let name=field.string
        editingURL=nil;editor=nil;field.finish=nil
        if restore {window?.makeFirstResponder(self)}
        field.removeFromSuperview()
        needsDisplay=true
        guard commit,name != u.lastPathComponent else{dropLog("rename cancelled or unchanged");return}
        dropLog("rename committing")
        let oldRoot=folder,oldPoint=positions[u.lastPathComponent]
        let oldBranches=expandedPaths.filter{$0==u.path || $0.hasPrefix(u.path+"/")}
        var before=stat()
        let valid=lstat(u.path,&before)==0
        ops.rename(u,to:name){[weak self] in
            guard let self=self,self.folder==oldRoot else{return}
            self.dropLog("rename callback")
            self.reload()
            let newPath=u.deletingLastPathComponent().appendingPathComponent(name).path
            guard valid,let v=self.urls.first(where:{$0.path==newPath}) else{return}
            var after=stat()
            guard lstat(v.path,&after)==0,after.st_dev==before.st_dev,after.st_ino==before.st_ino else{return}
            if !oldBranches.isEmpty {
                self.expandedPaths.subtract(oldBranches)
                for path in oldBranches {self.expandedPaths.insert(v.path+String(path.dropFirst(u.path.count)))}
                self.reload()
            }
            if u.deletingLastPathComponent().path==self.folder?.path {
                self.positions.removeValue(forKey:u.lastPathComponent)
                self.positions[name]=oldPoint
                UserDefaults.standard.set(self.positions,forKey:self.key)
            }
            self.selection=[v];self.anchor=v;self.keyboardItem=v
            self.showItem(v)
        }
    }
    private func navigate(_ e:NSEvent){
        guard !urls.isEmpty else{return}
        let current=keyboardItem.flatMap{selection.contains($0) ? $0 : nil} ?? chosen.first
        var target=urls[isListMode ? 0 : min(urls.count-1,page*capacity)]
        if let current=current,let i=urls.firstIndex(of:current) {
            let forward=e.keyCode==124 || e.keyCode==125
            if isListMode {
                if e.keyCode==124 {
                    if expandable.contains(current),!expandedPaths.contains(current.path) {toggleBranch(current);return}
                    guard i+1<urls.count,urls[i+1].deletingLastPathComponent().path==current.path else{return}
                    target=urls[i+1]
                } else if e.keyCode==123 {
                    if expandedPaths.contains(current.path) {toggleBranch(current);return}
                    guard let parent=urls.first(where:{$0.path==current.deletingLastPathComponent().path}) else{return}
                    target=parent
                } else {target=urls[max(0,min(urls.count-1,i+(forward ? 1 : -1)))]}
            } else if let origin=rects[current] {
                let horizontal=e.keyCode==123 || e.keyCode==124
                var best=CGFloat.infinity
                target=current
                for (url,r) in rects {
                    let dx=r.midX-origin.midX,dy=r.midY-origin.midY
                    let along=(horizontal ? dx : dy)*(forward ? 1 : -1)
                    guard along>2 else{continue}
                    let rank=along+abs(horizontal ? dy : dx)*3
                    if rank<best {target=url;best=rank}
                }
                if target==current && horizontal {
                    let next=page+(forward ? -1 : 1)
                    if next>=0 && next<pages {target=urls[next*capacity]}
                }
            }
        }
        if e.modifierFlags.contains(.shift),let a=anchor ?? current,let ai=urls.firstIndex(of:a),let ti=urls.firstIndex(of:target){
            anchor=a
            if isListMode {selection=Set(urls[min(ai,ti)...max(ai,ti)])} else {selection.insert(target)}
        } else {anchor=target;selection=[target]}
        keyboardItem=target;showItem(target)
    }
    private let ops = CanvasFiles()
    private var folder: URL?
    private var rootFolder:URL?
    private var parents=[URL]()
    private var canvasHeight:CGFloat {max(1,bounds.height-(!isListMode && !parents.isEmpty ? 45 : 0))}
    private var panelHovered=false
    private var panelTracking:NSTrackingArea?
    private var navigationRect:NSRect {
        let area=isListMode ? listFrame : bounds
        return NSRect(x:area.minX+9,y:area.maxY-39,width:max(1,area.width-18),height:29)
    }
    private var trackingFrame:NSRect {
        isListMode ? listFrame : navigationRect.insetBy(dx:-6,dy:-8)
    }
    private func updateHover(_ inside:Bool){
        guard inside != panelHovered else{return}
        panelHovered=inside
        needsDisplay=true
        window?.invalidateCursorRects(for:self)
    }
    private func refreshTracking(){
        let active=trackingFrame
        if panelTracking?.rect != active {
            if let previous=panelTracking {removeTrackingArea(previous)}
            let newArea=NSTrackingArea(rect:active,options:[.activeAlways,.mouseEnteredAndExited,.enabledDuringMouseDrag],owner:self,userInfo:nil)
            panelTracking=newArea
            addTrackingArea(newArea)
        }
        if let host = window {
            updateHover(active.contains(convert(host.mouseLocationOutsideOfEventStream, from: nil)))
        }
    }
    override func updateTrackingAreas(){
        super.updateTrackingAreas()
        refreshTracking()
    }
    override func mouseEntered(with event:NSEvent){
        if event.trackingArea === panelTracking {updateHover(true)}
        else {super.mouseEntered(with:event)}
    }
    override func mouseExited(with event:NSEvent){
        if event.trackingArea === panelTracking {updateHover(false)}
        else {super.mouseExited(with:event)}
    }
    private typealias Crumb=(index:Int,title:String,rect:NSRect)
    private var crumbs:[Crumb] {
        guard let current=folder, !parents.isEmpty else{return []}
        let area=navigationRect, names=(parents+[current]).enumerated().map{$0.offset==0 ? "桌面" : $0.element.lastPathComponent}
        let limit=max(4,Int(area.width/95))
        var indices=Array(names.indices)
        if indices.count>limit {indices=[0,-1]+Array(indices.suffix(limit-2))}
        let font=NSFont.systemFont(ofSize:12,weight:.medium)
        let spacing:CGFloat=17
        var available=max(1,area.width-12-spacing*CGFloat(indices.count-1))
        var left=area.minX+6
        var entries=[Crumb]()
        for (offset,id) in indices.enumerated() {
            let title=id<0 ? "…" : names[id]
            let natural=ceil((title as NSString).size(withAttributes:[.font:font]).width)+16
            let width=min(natural,available/CGFloat(indices.count-offset))
            entries.append((id,title,NSRect(x:left,y:area.minY,width:width,height:area.height)))
            available-=width;left+=width+spacing
        }
        return entries
    }
    private func visitAncestor(_ index:Int){
        guard parents.indices.contains(index) else{return}
        let ancestor=parents[index]
        parents=Array(parents.prefix(index))
        visit(ancestor);focus()
    }
    @objc private func chooseAncestor(_ sender:NSMenuItem){visitAncestor(sender.tag)}
    private func handleCrumb(_ point:NSPoint,event:NSEvent)->Bool {
        guard let hit=crumbs.first(where:{$0.rect.contains(point)}) else{return false}
        if hit.index<0 {
            let menu=NSMenu()
            for i in parents.indices.reversed() where i>0 && !crumbs.contains(where:{$0.index==i}) {
                let action=menu.addItem(withTitle:parents[i].lastPathComponent,action:#selector(chooseAncestor(_:)),keyEquivalent:"")
                action.target=self;action.tag=i
            }
            NSMenu.popUpContextMenu(menu,with:event,for:self)
        } else {visitAncestor(hit.index)}
        return true
    }
    private func openWithSystem(_ url:URL) {
        if !isListMode, (try? url.resourceValues(forKeys:[.isDirectoryKey]).isDirectory)==true,
           !NSWorkspace.shared.isFilePackage(atPath:url.path) {
            let finder=URL(fileURLWithPath:"/System/Library/CoreServices/Finder.app",isDirectory:true)
            NSWorkspace.shared.open([url],withApplicationAt:finder,configuration:NSWorkspace.OpenConfiguration()) { [weak self] _,error in
                if error != nil {DispatchQueue.main.async {self?.showFileMessage("无法在访达中打开文件夹")}}
            }
        } else {NSWorkspace.shared.open(url)}
    }
    private func openItem(_ url:URL){
        guard isListMode else {openWithSystem(url);return}
        guard let current=folder,let child=directory(url) else{NSWorkspace.shared.open(url);return}
        var intermediates=[URL]()
        var cursor=child.deletingLastPathComponent()
        while cursor.path != current.path {
            guard cursor.path != "/",intermediates.count<32 else{return}
            intermediates.append(cursor)
            cursor=cursor.deletingLastPathComponent()
        }
        parents.append(current)
        parents.append(contentsOf:intermediates.reversed())
        visit(child)
        focus()
    }
    @objc private func upDirectory(){
        guard let parent=parents.popLast() else{return}
        visit(parent)
        focus()
    }
    @objc private func backToRoot(){
        guard let root=rootFolder else{return}
        parents.removeAll()
        visit(root)
        focus()
    }
    private func drawNavigation(_ attrs:[NSAttributedString.Key:Any]){
        let items=crumbs
        guard let last=items.last else{return}
        var area=navigationRect
        area.size.width=last.rect.maxX+6-area.minX
        NSColor.black.withAlphaComponent(0.38).setFill()
        NSBezierPath(roundedRect:area,xRadius:8,yRadius:8).fill()
        for entry in items {
            var style=attrs
            if entry.index==parents.count {style[.font]=NSFont.systemFont(ofSize:12,weight:.semibold)}
            if entry.index != 0 {
                ("›" as NSString).draw(in:NSRect(x:entry.rect.minX-17,y:entry.rect.minY+6,width:17,height:18),withAttributes:attrs)
            }
            (entry.title as NSString).draw(in:entry.rect.insetBy(dx:3,dy:6),withAttributes:style)
        }
    }
    private var urls = [URL]()
    private var rects = [URL:NSRect]()
    private var selection = Set<URL>()
    private var positions = [String:[Double]]()
    private var watch: DispatchSourceFileSystemObject?
    private var start = NSPoint.zero
    private var pressed: URL?
    private var original = Set<URL>()
    private var rubber: NSRect?
    private var clearListSelectionOnClick = false
    private var page = 0
    private(set) var isListMode = UserDefaults.standard.bool(forKey:"CanvasListMode")
    private var sortIndex = min(4,max(0,UserDefaults.standard.integer(forKey:"CanvasSortColumn")))
    private var descending = UserDefaults.standard.bool(forKey:"CanvasSortDescending")
    private let titles=["名称","修改日期","大小","种类","添加日期"]
    private let rowHeight: CGFloat = 26
    private var listTop: CGFloat { listFrame.minY + 35 }
    private var scrollY:CGFloat=0
    private var anchor:URL?
    private var info=[URL:URLResourceValues]()
    private let dateFormat:DateFormatter = {
        let f=DateFormatter(); f.dateFormat="yyyy/MM/dd HH:mm"; return f
    }()
    private var panelValues = UserDefaults.standard.array(forKey:"CanvasPanelRatios") as? [Double] ?? [0,1,1]
    var workspaceSize:NSSize = .zero {
        didSet {
            guard workspaceSize != oldValue else { return }
            if movingPanel { stopMovingPanel() }
            else if gestureWorkspace != nil { finishPanelResize() }
            else { arrange() }
        }
    }
    var interactiveListFrame:NSRect {
        liveResizeFrame ?? Self.restoredPanel(panelValues, within:listWorkspace)
    }
    private var actualPanelFrame:NSRect {
        guard let frame=window?.frame,let workspace=NSScreen.screens.first?.visibleFrame else {return interactiveListFrame}
        return Self.listRect(for:frame, in:workspace)
    }
    static func listRect(for frame:NSRect, in workspace:NSRect) -> NSRect {
        NSRect(x:frame.minX-workspace.minX,y:workspace.maxY-frame.maxY,width:frame.width,height:frame.height)
    }
    static func windowRect(for list:NSRect, in workspace:NSRect) -> NSRect {
        NSRect(x:workspace.minX+list.minX,y:workspace.maxY-list.maxY,width:list.width,height:list.height)
    }
    var onInteractionFrameChange:(()->Void)? {
        didSet { lastInteractionFrame=nil;notifyInteractionFrame() }
    }
    private var lastInteractionFrame:(mode:Bool,frame:NSRect,bounds:NSRect)?
    private func notifyInteractionFrame(){
        guard let notify=onInteractionFrameChange else{return}
        let area=isListMode ? interactiveListFrame : bounds
        if let last=lastInteractionFrame,last.mode==isListMode,last.frame==area,last.bounds==bounds {return}
        lastInteractionFrame=(isListMode,area,bounds)
        notify()
    }
    private var liveResizeFrame: NSRect?
    private var gestureWorkspace: NSRect?
    private var listFrame:NSRect {
        NSRect(origin:.zero,size:interactiveListFrame.size)
    }
    static func restoredPanel(_ values:[Double], within area:NSRect) -> NSRect {
        let v = values.count >= 3 && values.allSatisfy({$0.isFinite}) ? values : [0,1,1]
        let width=min(area.width,max(520,(area.width*CGFloat(v[1])).rounded()))
        let height=min(area.height,max(144,(area.height*CGFloat(v[2])).rounded()))
        let x=min(area.width-width,max(0,(area.width*CGFloat(v[0])).rounded()))
        let y=min(area.height-height,max(0,(area.height*CGFloat(v.count>3 ? v[3] : 0)).rounded()))
        return NSRect(x:area.minX+x,y:area.minY+y,width:width,height:height)
    }
    static func panelRatios(_ frame:NSRect, within area:NSRect) -> [Double] {
        [Double((frame.minX-area.minX)/area.width),Double(frame.width/area.width),
         Double(frame.height/area.height),Double((frame.minY-area.minY)/area.height)]
    }
    private let listScrollBarWidth: CGFloat = 12
    private var listBodyHeight: CGFloat { max(1, listFrame.maxY - listTop - (parents.isEmpty ? 9 : 42)) }
    private var listContent: NSRect {
        let frame = listFrame
        let scrollbar = scrollLimit > 0 ? listScrollBarWidth : 0
        return NSRect(x: frame.minX + 5, y: listTop,
                      width: max(1, frame.width - 12 - scrollbar), height: listBodyHeight)
    }
    private var movingPanel=false
    private func dragPanel(to point:NSPoint){
        let area=gestureWorkspace ?? listWorkspace
        let dx=point.x-start.x,dy=point.y-start.y
        guard hypot(dx,dy)>2 || liveResizeFrame != nil else{return}
        let x=min(area.maxX-resizeStart.width,max(area.minX,(resizeStart.minX+dx).rounded()))
        let y=min(area.maxY-resizeStart.height,max(area.minY,(resizeStart.minY+dy).rounded()))
        liveResizeFrame=NSRect(origin:NSPoint(x:x,y:y),size:resizeStart.size)
        arrange()
    }
    private func stopMovingPanel(){
        guard movingPanel else{return}
        movingPanel=false
        finishPanelResize()
        NSCursor.pop()
        window?.invalidateCursorRects(for:self);needsDisplay=true
    }
    // CGEvent locations are global, positive down and timestamped with the event.
    // Sampling the live mouse when this event is processed can use a later gesture.
    private func screenPoint(for event:NSEvent)->NSPoint {
        if let point=event.cgEvent?.location {return point}
        let point=window?.convertPoint(toScreen:event.locationInWindow) ?? NSEvent.mouseLocation
        return NSPoint(x:point.x,y:(NSScreen.screens.first?.frame.maxY ?? 0)-point.y)
    }
    private func trackPanel(_ event:NSEvent){
        let mouse=screenPoint(for:event)
        let anchored=NSPoint(x:start.x+mouse.x-screenDragStart.x,y:start.y+mouse.y-screenDragStart.y)
        if movingPanel {dragPanel(to:anchored)} else {resizePanel(anchored)}
    }
    private var screenDragStart=NSPoint.zero
    private var resizeStart=NSRect.zero
    private var resizeSide=0
    private var resizeBottom=false
    private var resizeTop=false
    private var headerClick=false
    private lazy var scroller:NSScroller = {
        let bar=NSScroller(frame:NSRect(x:0,y:0,width:16,height:160))
        bar.scrollerStyle = .legacy
        bar.controlSize = .small
        bar.appearance = NSAppearance(named:.darkAqua)
        bar.target=self;bar.action=#selector(scrollList(_:))
        bar.isHidden=true
        return bar
    }()
    @objc private func scrollList(_ bar:NSScroller){
        cancelPendingRename()
        switch bar.hitPart {
        case .decrementPage:scrollY -= listContent.height
        case .incrementPage:scrollY += listContent.height
        case .decrementLine:scrollY -= rowHeight
        case .incrementLine:scrollY += rowHeight
        default:scrollY=CGFloat(bar.doubleValue)*scrollLimit
        }
        arrange()
    }
    private var order:[Int] = {
        let a=UserDefaults.standard.array(forKey:"CanvasColumnOrder") as? [Int] ?? []
        return a.sorted()==Array(0..<5) ? a : Array(0..<5)
    }()
    private var hiddenColumns:Set<Int> = {
        let ids=Set(UserDefaults.standard.array(forKey:"CanvasHiddenColumns") as? [Int] ?? []).intersection(0..<5)
        return ids.count<5 ? ids : []
    }()
    private var visibleColumns:[Int] {order.filter{!hiddenColumns.contains($0)}}
    private var headerSource:Int?
    private var headerDestination:Int?
    private static let initialWeights:[CGFloat]=[39,18,11,14,18]
    private var columnWeights:[CGFloat] = {
        guard let list=UserDefaults.standard.array(forKey:"CanvasColumnWeights") as? [Double],
              list.count==5,list.allSatisfy({$0.isFinite && $0>0 && $0<=101}) else {return CanvasView.initialWeights}
        return list.map{CGFloat($0)}
    }()
    private let minimumWidths:[CGFloat]=[105,86,57,66,86]
    private var resizingColumn:(slot:Int,left:Int,right:Int,startLeft:CGFloat,sum:CGFloat,scale:CGFloat)?
    private var columns:[CGFloat] {
        let c=listContent, visible=visibleColumns
        let total=visible.reduce(CGFloat(0)){$0+columnWeights[$1]}
        let minimum=visible.reduce(CGFloat(0)){$0+minimumWidths[$1]}
        let width=max(1,c.width-8)
        let factor=min(1,width/minimum)
        let extra=max(0,width-minimum)
        var result=[c.minX+4]
        for k in visible {
            let cellWidth=minimumWidths[k]*factor+extra*columnWeights[k]/total
            result.append((result.last ?? 0)+cellWidth)
        }
        return result
    }
    private func beginColumnResize(at point:NSPoint)->Bool {
        let visible=visibleColumns,xs=columns
        guard visible.count>1,let slot=(1..<visible.count).first(where:{abs(xs[$0]-point.x)<=5}) else {return false}
        let left=visible[slot-1],right=visible[slot]
        let extra=listContent.width-8-visible.reduce(CGFloat(0)){$0+minimumWidths[$1]}
        guard extra>0 else{return false}
        let factor=visible.reduce(CGFloat(0)){$0+columnWeights[$1]}/extra
        resizingColumn=(slot,left,right,columnWeights[left],columnWeights[left]+columnWeights[right],factor)
        headerSource=nil;headerDestination=nil;pressed=nil;rubber=nil
        NSCursor.resizeLeftRight.push()
        needsDisplay=true
        return true
    }
    private func finishColumnResize(){
        guard resizingColumn != nil else{return}
        resizingColumn=nil
        NSCursor.pop()
        saveColumns()
    }
    private func headerSlot(_ x:CGFloat)->Int {
        let xs=columns
        return xs.indices.dropLast().first(where:{x<xs[$0+1]}) ?? max(0,xs.count-2)
    }
    private func columnsMenu()->NSMenu {
        let menu=NSMenu()
        menu.autoenablesItems=false
        for id in order {
            let entry=menu.addItem(withTitle:titles[id],action:#selector(changeColumn(_:)),keyEquivalent:"")
            entry.target=self;entry.tag=id
            entry.state=hiddenColumns.contains(id) ? .off : .on
            entry.isEnabled=entry.state == .off || visibleColumns.count>1
        }
        menu.addItem(.separator())
        let reset=menu.addItem(withTitle:"恢复默认列",action:#selector(defaultColumns),keyEquivalent:"")
        reset.target=self
        return menu
    }
    @objc private func defaultColumns(){
        order=Array(titles.indices);hiddenColumns=[];columnWeights=Self.initialWeights;saveColumns()
    }
    @objc private func changeColumn(_ item:NSMenuItem){
        if hiddenColumns.contains(item.tag) {hiddenColumns.remove(item.tag)}
        else if visibleColumns.count>1 {hiddenColumns.insert(item.tag)}
        saveColumns()
    }
    private func saveColumns(){
        UserDefaults.standard.set(columnWeights.map{Double($0)},forKey:"CanvasColumnWeights")
        UserDefaults.standard.set(order,forKey:"CanvasColumnOrder")
        UserDefaults.standard.set(Array(hiddenColumns),forKey:"CanvasHiddenColumns")
        arrange()
        window?.invalidateCursorRects(for:self)
    }
    private struct PanelEdge {
        let rect:NSRect
        let side:Int
        let vertical:Int
        var cursor:NSCursor {
            if side==0 {return .resizeUpDown}
            if vertical==0 {return .resizeLeftRight}
            if #available(macOS 15.0,*) {
                let position:NSCursor.FrameResizePosition = vertical<0 ? (side<0 ? .topLeft : .topRight) : (side<0 ? .bottomLeft : .bottomRight)
                return .frameResize(position:position,directions:.all)
            }
            return .crosshair
        }
    }
    private var edges:[PanelEdge] {
        let f=listFrame,corner:CGFloat=15,edge:CGFloat=7
        var values=[PanelEdge]()
        for x in [-1,1] {
            for y in [-1,1] {
                values.append(PanelEdge(rect:NSRect(x:x<0 ? f.minX : f.maxX-corner,y:y<0 ? f.minY : f.maxY-corner,width:corner,height:corner),side:x,vertical:y))
            }
            values.append(PanelEdge(rect:NSRect(x:x<0 ? f.minX : f.maxX-edge,y:f.minY+corner,width:edge,height:f.height-2*corner),side:x,vertical:0))
            values.append(PanelEdge(rect:NSRect(x:f.minX+corner,y:x<0 ? f.minY : f.maxY-edge,width:f.width-2*corner,height:edge),side:0,vertical:x))
        }
        return values
    }
    override var mouseDownCanMoveWindow: Bool { false }
    override func hitTest(_ point:NSPoint)->NSView? {
        if isListMode,!isHidden,let parent=superview {
            let local=convert(point,from:parent)
            if edges.contains(where:{$0.rect.contains(local)}) {return self}
        }
        return super.hitTest(point)
    }
    override func resetCursorRects(){
        super.resetCursorRects()
        for entry in crumbs where entry.index != parents.count {addCursorRect(entry.rect,cursor:.pointingHand)}
        guard isListMode else{return}
        let f=listFrame
        for x in columns.dropFirst().dropLast(){
            addCursorRect(NSRect(x:x-5,y:f.minY+7,width:10,height:28),cursor:.resizeLeftRight)
        }
        for edge in edges {addCursorRect(edge.rect,cursor:edge.cursor)}
    }
    static func resizedPanel(from original: NSRect, within workspace: NSRect, delta: NSPoint,
                             side: Int, top: Bool, bottom: Bool) -> NSRect {
        let minimumWidth = min(workspace.width, 520)
        let minimumHeight = min(workspace.height, 144)
        var left = original.minX, right = original.maxX
        var upper = original.minY, lower = original.maxY
        if side < 0 { left = max(workspace.minX, min(right - minimumWidth, left + delta.x)) }
        if side > 0 { right = min(workspace.maxX, max(left + minimumWidth, right + delta.x)) }
        if top { upper = max(workspace.minY, min(lower - minimumHeight, upper + delta.y)) }
        if bottom { lower = min(workspace.maxY, max(upper + minimumHeight, lower + delta.y)) }
        return NSRect(x: left.rounded(), y: upper.rounded(),
                      width: right.rounded() - left.rounded(), height: lower.rounded() - upper.rounded())
    }

    private var listWorkspace: NSRect {
        NSRect(x: 12, y: 10, width: max(1, floor(workspaceSize.width - 24)), height: max(1, floor(workspaceSize.height - 20)))
    }

    private func resizePanel(_ pointer: NSPoint) {
        let delta = NSPoint(x: pointer.x - start.x, y: pointer.y - start.y)
        liveResizeFrame = Self.resizedPanel(from: resizeStart, within: gestureWorkspace ?? listWorkspace, delta: delta,
                                           side: resizeSide, top: resizeTop, bottom: resizeBottom)
        arrange()
    }

    private func finishPanelResize() {
        if let frame = liveResizeFrame {
            panelValues = Self.panelRatios(frame, within:gestureWorkspace ?? listWorkspace)
            UserDefaults.standard.set(panelValues, forKey: "CanvasPanelRatios")
        }
        liveResizeFrame = nil
        gestureWorkspace = nil
        resizeSide = 0
        resizeBottom = false
        resizeTop = false
        arrange()
    }
    @objc func toggleListMode(){
        cancelPendingRename()
        endRename(false)
        finishColumnResize()
        stopMovingPanel()
        if gestureWorkspace != nil { finishPanelResize() }
        isListMode.toggle()
        if !isListMode {
            forgetCut()
            if !parents.isEmpty,let root=rootFolder {parents=[];visit(root)}
        }
        window?.invalidateCursorRects(for:self)
        UserDefaults.standard.set(isListMode,forKey:"CanvasListMode")
        page=0; scrollY=0; selection=[]; anchor=nil; reload()
        notifyInteractionFrame()
        NotificationCenter.default.post(name:.init("CanvasModeChanged"),object:self)
    }
    @objc private func chooseSort(_ item:NSMenuItem){sortBy(item.tag)}
    private func sortBy(_ index:Int){
        descending = index==sortIndex ? !descending : (index==1 || index==4)
        sortIndex=index
        UserDefaults.standard.set(index,forKey:"CanvasSortColumn")
        UserDefaults.standard.set(descending,forKey:"CanvasSortDescending")
        if !isListMode {positions.removeAll();UserDefaults.standard.removeObject(forKey:key)}
        page=0;scrollY=0;reload()
    }
    private func sortEntries(_ items:inout [URL]){
        let data=info, index=sortIndex, reverse=descending
        items.sort { a,b in
            let x=data[a], y=data[b]
            var comparison=ComparisonResult.orderedSame
            switch index {
            case 1:comparison=(x?.contentModificationDate ?? .distantPast).compare(y?.contentModificationDate ?? .distantPast)
            case 2:comparison=NSNumber(value:x?.fileSize ?? -1).compare(NSNumber(value:y?.fileSize ?? -1))
            case 3:comparison=(x?.localizedTypeDescription ?? "").localizedStandardCompare(y?.localizedTypeDescription ?? "")
            case 4:comparison=(x?.addedToDirectoryDate ?? .distantPast).compare(y?.addedToDirectoryDate ?? .distantPast)
            default:break
            }
            if comparison == .orderedSame {comparison=a.lastPathComponent.localizedStandardCompare(b.lastPathComponent)}
            return comparison == (reverse ? .orderedDescending : .orderedAscending)
        }
    }
    private var scrollLimit:CGFloat {max(0,CGFloat(urls.count)*rowHeight-listBodyHeight)}
    override func scrollWheel(with e:NSEvent){
        cancelPendingRename()
        guard isListMode,listFrame.contains(convert(e.locationInWindow,from:nil)) else {super.scrollWheel(with:e);return}
        scrollY -= e.scrollingDeltaY*(e.hasPreciseScrollingDeltas ? 1 : rowHeight)
        arrange()
    }
    private(set) var hasOpaqueListBackground = UserDefaults.standard.bool(forKey: "DeskFolderOpaqueListBackground")

    @objc func toggleListBackground() {
        hasOpaqueListBackground.toggle()
        UserDefaults.standard.set(hasOpaqueListBackground, forKey: "DeskFolderOpaqueListBackground")
        needsDisplay = true
    }

    private func addListBackgroundItem(to menu: NSMenu) {
        let item = menu.addItem(withTitle: "不透明背景", action: #selector(toggleListBackground), keyEquivalent: "")
        item.target = self
        item.state = hasOpaqueListBackground ? .on : .off
    }

    private func drawList(_ attrs:[NSAttributedString.Key:Any]){
        let xs=columns
        let paragraph=NSMutableParagraphStyle();paragraph.lineBreakMode = .byTruncatingMiddle
        var label=attrs;label[.paragraphStyle]=paragraph
        NSGraphicsContext.saveGraphicsState()
        defer {NSGraphicsContext.restoreGraphicsState()}
        let panel=listFrame, body=listContent
        let perimeter=NSBezierPath(roundedRect:panel.insetBy(dx:0.5,dy:0.5),xRadius:9,yRadius:9)
        if hasOpaqueListBackground {
            NSColor(srgbRed: 43.0 / 255, green: 44.0 / 255, blue: 40.0 / 255, alpha: 1).setFill()
            perimeter.fill()
        }
        perimeter.addClip()
        if panelHovered || resizeSide != 0 || resizeBottom || resizeTop {
            NSColor.white.withAlphaComponent(0.28).setStroke()
            perimeter.stroke()
        }
        let header=NSRect(x:panel.minX,y:panel.minY,width:panel.width,height:32)
        NSColor.black.withAlphaComponent(0.36).setFill()
        NSBezierPath(roundedRect:header,xRadius:8,yRadius:8).fill()
        let visible=visibleColumns
        for (i,id) in visible.enumerated() {
            if let to=headerDestination,let from=headerSource {
                if i==from {
                    NSColor.white.withAlphaComponent(0.17).setFill()
                    NSRect(x:xs[i],y:header.minY,width:xs[i+1]-xs[i],height:header.height).fill()
                }
                if i==to {
                    NSColor.controlAccentColor.setFill()
                    NSRect(x:xs[i>from ? i+1 : i]-1.5,y:header.minY+2,width:3,height:header.height-4).fill()
                }
            }
            label[.font]=NSFont.systemFont(ofSize:12,weight:id==sortIndex ? .bold : .medium)
            let name=titles[id]+(id==sortIndex ? (descending ? "  ↓" : "  ↑") : "")
            let end=xs[i+1]
            (name as NSString).draw(in:NSRect(x:xs[i]+6,y:header.minY+8,width:max(0,end-xs[i]-10),height:18),withAttributes:label)
            if i>0 {NSColor.white.withAlphaComponent(0.2).setFill();NSRect(x:xs[i],y:header.minY+8,width:1,height:16).fill()}
        }
        if let drag=resizingColumn,drag.slot<xs.count {
            NSColor.controlAccentColor.setFill()
            NSRect(x:xs[drag.slot]-1,y:panel.minY+4,width:2,height:panel.height-11).fill()
        }
        NSBezierPath(rect:body).addClip()
        let first=max(0,Int(scrollY/rowHeight))
        let last=min(urls.count,first+Int(body.height/rowHeight)+2)
        guard first<last else{return}
        for i in first..<last {
            let u=urls[i]
            guard let r=rects[u] else {continue}
            let target=targetFolder==u
            let bg=NSBezierPath(roundedRect:r.insetBy(dx:0,dy:0.5),xRadius:5,yRadius:5)
            NSColor.black.withAlphaComponent(i%2==0 ? 0.15 : 0.24).setFill();bg.fill()
            if target || selection.contains(u) {
                (target ? NSColor.controlAccentColor.withAlphaComponent(0.7) : NSColor.white.withAlphaComponent(0.24)).setFill();bg.fill()
                NSColor.white.withAlphaComponent(target ? 0.95 : 0.46).setStroke();bg.stroke()
            }
            if expandable.contains(u) {
                let arrow=disclosureRect(r)
                let line=NSBezierPath()
                line.move(to:NSPoint(x:-2.5,y:-4));line.line(to:NSPoint(x:1.5,y:0));line.line(to:NSPoint(x:-2.5,y:4))
                var transform=AffineTransform(translationByX:arrow.midX,byY:arrow.midY)
                if expandedPaths.contains(u.path) {transform.rotate(byDegrees:90)}
                line.transform(using:transform)
                line.lineWidth=1.7;line.lineCapStyle = .round;line.lineJoinStyle = .round
                NSColor.white.withAlphaComponent(0.9).setStroke();line.stroke()
            }
            NSWorkspace.shared.icon(forFile:u.path).draw(in:icon(r),from:.zero,operation:.sourceOver,fraction:cutSet.contains(u) ? 0.4 : 1,respectFlipped:true,hints:nil)
            let value=info[u]
            let bytes=value?.isDirectory==true ? "—" : value?.fileSize.map{ByteCountFormatter.string(fromByteCount:Int64($0),countStyle:.file)} ?? "—"
            let fields=[u.lastPathComponent,value?.contentModificationDate.map{dateFormat.string(from:$0)} ?? "—",bytes,value?.localizedTypeDescription ?? "—",value?.addedToDirectoryDate.map{dateFormat.string(from:$0)} ?? "—"]
            for (slot,j) in visible.enumerated() {
                let hasIcon=slot==(visible.firstIndex(of:0) ?? 0)
                if hasIcon && u==editingURL {continue}
                let x=hasIcon ? treeIconX(r)+24 : xs[slot]+8
                label[.font]=NSFont.systemFont(ofSize:j==0 ? 13 : 12,weight:j==0 ? .medium : .regular)
                label[.foregroundColor]=NSColor.white.withAlphaComponent(j==0 ? 1 : 0.88)
                (fields[j] as NSString).draw(in:NSRect(x:x,y:r.minY+5,width:max(0,xs[slot+1]-x-8),height:18),withAttributes:label)
            }
        }
    }
    private var targetFolder: URL?
    private var pendingActions = [(id:UUID, label:String)]()
    func showFileMessage(_ text:String){
        let id=UUID()
        pendingActions.append((id,text))
        needsDisplay=true
        DispatchQueue.main.asyncAfter(deadline:.now()+7) { [weak self] in
            self?.pendingActions.removeAll{$0.id==id}
            self?.needsDisplay=true
        }
    }
    private func feedback(_ action:String, count:Int) -> () -> Void {
        let id=UUID()
        pendingActions.append((id,"正在"+action+" "+String(count)+" 项…"))
        needsDisplay=true
        displayIfNeeded()
        DispatchQueue.main.asyncAfter(deadline:.now()+5) { [weak self] in
            guard let self=self,let i=self.pendingActions.firstIndex(where:{$0.id==id}) else {return}
            self.pendingActions[i].label=action+"仍在进行，请稍候…"
            self.needsDisplay=true
            self.dropLog("pending callback")
        }
        return { [weak self] in
            DispatchQueue.main.async {
                self?.dropLog("operation callback")
                self?.pendingActions.removeAll{$0.id==id}
                self?.reload()
            }
        }
    }
    private func eligibleFolder(at point:NSPoint, excludeSelection:Bool=true) -> URL? {
        guard let candidate=item(point), !excludeSelection || !selection.contains(candidate) else {return nil}
        return directory(candidate)
    }
    private var expandedPaths=Set<String>()
    private var expandable=Set<URL>()
    private var depths=[URL:Int]()
    private var branchWatches=[String:DispatchSourceFileSystemObject]()
    private let maxDepth=24
    private func treeIconX(_ rect:NSRect)->CGFloat {
        let xs=columns,slot=visibleColumns.firstIndex(of:0) ?? 0
        let i=Int(((rect.minY-listTop+scrollY)/rowHeight).rounded())
        let depth=urls.indices.contains(i) ? depths[urls[i]] ?? 0 : 0
        return xs[slot]+21+min(CGFloat(depth)*16,max(0,xs[slot+1]-xs[slot]-86))
    }
    private func disclosureRect(_ rect:NSRect)->NSRect {
        NSRect(x:treeIconX(rect)-19,y:rect.minY+2,width:18,height:rowHeight-4)
    }
    private func toggleBranch(_ url:URL) {
        guard expandable.contains(url),directory(url) != nil else{return}
        if !expandedPaths.insert(url.path).inserted {expandedPaths.remove(url.path)}
        reload()
    }
    private func directory(_ candidate:URL) -> URL? {
        guard let base=folder, candidate.path.hasPrefix(base.path+"/") else{return nil}
        var current=candidate
        for _ in 0...maxDepth {
            var item=stat()
            guard lstat(current.path,&item)==0,(item.st_mode & S_IFMT)==S_IFDIR,
                  !NSWorkspace.shared.isFilePackage(atPath:current.path) else{return nil}
            current=current.deletingLastPathComponent()
            if current.path==base.path {return candidate}
        }
        return nil
    }
    private func updateBranchWatches(_ active:Set<String>){
        for path in Array(branchWatches.keys) where !active.contains(path) {
            branchWatches.removeValue(forKey:path)?.cancel()
        }
        for path in active where branchWatches[path]==nil {
            guard branchWatches.count<96 else {break}
            let fd=open(path,O_EVTONLY | O_NOFOLLOW | O_DIRECTORY)
            if fd<0 {continue}
            let watcher=DispatchSource.makeFileSystemObjectSource(fileDescriptor:fd,eventMask:[.write,.rename,.delete,.revoke,.attrib,.extend],queue:.main)
            watcher.setEventHandler { [weak self,weak watcher] in
                guard let self=self else{return}
                if let event=watcher?.data,!event.intersection([.rename,.delete,.revoke]).isEmpty {self.branchWatches.removeValue(forKey:path)?.cancel()}
                NSObject.cancelPreviousPerformRequests(withTarget:self,selector:#selector(self.reload),object:nil)
                self.perform(#selector(self.reload),with:nil,afterDelay:0.16)
            }
            watcher.setCancelHandler {Darwin.close(fd)}
            branchWatches[path]=watcher;watcher.resume()
        }
    }
    private static let legacyFiles = NSPasteboard.PasteboardType("NSFilenamesPboardType")
    private static let dropTypes: [NSPasteboard.PasteboardType] = [.fileURL, legacyFiles]
    private static let logQueue = DispatchQueue(label: "local.deskcanvas.drop")
    private func dropLog(_ stage: String) {
        Self.logQueue.async {
            let file = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/DeskCanvasDrop.log")
            let data = Data((ISO8601DateFormatter().string(from: Date()) + " " + stage + "\n").utf8)
            do {
                if !FileManager.default.fileExists(atPath:file.path) {
                    try data.write(to:file,options:.withoutOverwriting)
                    return
                }
                let fd = Darwin.open(file.path,O_WRONLY | O_NOFOLLOW | O_NONBLOCK | O_APPEND)
                guard fd >= 0 else {return}
                let handle = FileHandle(fileDescriptor:fd,closeOnDealloc:true)
                defer {try? handle.close()}
                var info = stat()
                guard fstat(fd,&info)==0,info.st_mode & S_IFMT == S_IFREG,info.st_nlink==1,info.st_uid==getuid() else {return}
                if info.st_size > 65536 {try handle.truncate(atOffset:0)}
                try handle.write(contentsOf:data)
            } catch {}
        }
    }
    private var failed = false
    private var size: CGFloat = 62
    private var cell: NSSize { NSSize(width:max(108,size+36), height:size+48) }
    private var cols:Int { max(1,Int((bounds.width-20)/cell.width)) }
    private var rows:Int { max(1,Int((canvasHeight-24)/cell.height)) }
    private var capacity:Int { rows*cols }
    private var pages:Int { max(1,(urls.count+capacity-1)/capacity) }
    private var key:String { "IconPositions:" + (folder?.path ?? "") }
    private var chosen:[URL] { urls.filter(selection.contains) }
    // Transfer a selected subtree once even when its visible children are selected too.
    private var transferSelection:[URL] {
        let entries=chosen
        guard isListMode,entries.count>1 else{return entries}
        let paths=Set(entries.map{$0.path})
        return entries.filter { u in
            var cursor=u.deletingLastPathComponent()
            while cursor.path != "/" && cursor.path != folder?.path {
                if paths.contains(cursor.path) {return false}
                cursor=cursor.deletingLastPathComponent()
            }
            return true
        }
    }
    override var isFlipped:Bool { true }
    override var acceptsFirstResponder:Bool { true }
    override func acceptsFirstMouse(for event:NSEvent?) -> Bool { true }
    override init(frame:NSRect) {
        super.init(frame:frame)
        addSubview(scroller)
        registerForDraggedTypes(Self.dropTypes)
        dropLog("registered")
        let s = UserDefaults.standard.double(forKey:"CanvasIconSize")
        if s >= 40 && s <= 94 { size = CGFloat(s) }
    }
    required init?(coder:NSCoder) { fatalError() }
    deinit { watch?.cancel();cutTimer?.invalidate();branchWatches.values.forEach{$0.cancel()} }
    func setFolder(_ url:URL) {
        let root=url.standardizedFileURL
        if rootFolder?.path==root.path,folder != nil {reload();return}
        expandedPaths.removeAll();rootFolder=root;parents.removeAll()
        visit(root)
    }
    private func visit(_ url:URL) {
        cancelPendingRename()
        NSObject.cancelPreviousPerformRequests(withTarget:self,selector:#selector(reload),object:nil)
        keyboardItem=nil;pressed=nil;rubber=nil;original=[];targetFolder=nil
        window?.invalidateCursorRects(for:self)
        scrollY=0;anchor=nil
        endRename(false)
        folder=url.standardizedFileURL
        selection.removeAll()
        positions=UserDefaults.standard.dictionary(forKey:key) as? [String:[Double]] ?? [:]
        page=0
        watch?.cancel()
        watch=nil
        let fd=open(url.path,O_EVTONLY)
        if fd >= 0 {
            let source=DispatchSource.makeFileSystemObjectSource(fileDescriptor:fd,eventMask:[.write,.rename,.delete,.revoke,.attrib,.extend],queue:.main)
            source.setEventHandler { [weak self] in
                guard let self=self else {return}
                NSObject.cancelPreviousPerformRequests(withTarget:self,selector:#selector(self.reload),object:nil)
                self.perform(#selector(self.reload),with:nil,afterDelay:0.16)
            }
            source.setCancelHandler { Darwin.close(fd) }
            watch=source
            source.resume()
        }
        reload()
    }
    @objc private func reload() {
        guard let root=folder else {return}
        let keys:Set<URLResourceKey> = isListMode || sortIndex != 0 ? [.contentModificationDateKey,.addedToDirectoryDateKey,.fileSizeKey,.localizedTypeDescriptionKey,.isDirectoryKey,.isPackageKey,.isSymbolicLinkKey] : []
        urls.removeAll(keepingCapacity:true);info.removeAll(keepingCapacity:true)
        depths.removeAll(keepingCapacity:true);expandable.removeAll(keepingCapacity:true)
        var active=Set<String>()
        func appendLevel(_ parent:URL,_ depth:Int) throws {
            var siblings=try FileManager.default.contentsOfDirectory(at:parent,includingPropertiesForKeys:Array(keys),options:.skipsHiddenFiles)
            if !keys.isEmpty {for u in siblings {info[u]=try? u.resourceValues(forKeys:keys)}}
            sortEntries(&siblings)
            for u in siblings {
                urls.append(u)
                guard isListMode else{continue}
                depths[u]=depth
                guard depth<maxDepth,let value=info[u],value.isDirectory==true,value.isSymbolicLink != true,value.isPackage != true else{continue}
                expandable.insert(u)
                guard expandedPaths.contains(u.path),directory(u) != nil else{continue}
                do {
                    try appendLevel(u,depth+1)
                    active.insert(u.path)
                } catch {
                    expandedPaths.remove(u.path)
                    showFileMessage("无法展开该文件夹，请检查权限和同步状态")
                }
            }
        }
        do {try appendLevel(root,0);failed=false}
        catch {urls=[];failed=true}
        updateBranchWatches(active)
        selection.formIntersection(urls)
        arrange()
    }
    override func layout() { super.layout(); arrange();window?.invalidateCursorRects(for:self) }
    private func bounded(_ p:NSPoint) -> NSRect {
        NSRect(x:min(max(0,p.x),max(0,bounds.width-cell.width)),y:min(max(0,p.y),max(0,canvasHeight-cell.height)),width:cell.width,height:cell.height)
    }
    private func arrange() {
        defer {notifyInteractionFrame();updateEditor();refreshTracking()}
        page=min(page,pages-1)
        rects.removeAll()
        scroller.isHidden = !isListMode || scrollLimit<=0
        if isListMode {
            let body=listContent
            scrollY=min(scrollLimit,max(0,scrollY))
            if !scroller.isHidden {
                scroller.frame=NSRect(x:body.maxX,y:body.minY,width:listScrollBarWidth,height:body.height)
                scroller.knobProportion=body.height/(body.height+scrollLimit)
                scroller.doubleValue=Double(scrollY/scrollLimit)
            }
            for (i,u) in urls.enumerated(){rects[u]=NSRect(x:body.minX,y:listTop+CGFloat(i)*rowHeight-scrollY,width:body.width,height:rowHeight)}
            needsDisplay=true
            return
        }
        let visible=urls.dropFirst(page*capacity).prefix(capacity)
        var slots=(0..<capacity).map { i in bounded(NSPoint(x:bounds.width-10-CGFloat(i/rows+1)*cell.width,y:10+CGFloat(i%rows)*cell.height)) }
        for url in visible {
            guard let pt=positions[url.lastPathComponent],pt.count==2 else {continue}
            let r=bounded(NSPoint(x:pt[0],y:pt[1]))
            rects[url]=r
            if let i=slots.indices.min(by:{hypot(slots[$0].midX-r.midX,slots[$0].midY-r.midY)<hypot(slots[$1].midX-r.midX,slots[$1].midY-r.midY)}) { slots.remove(at:i) }
        }
        for url in visible where rects[url]==nil {
            if let i=slots.firstIndex(where:{ s in !rects.values.contains(where:{$0.intersects(s.insetBy(dx:8,dy:8))}) }) {rects[url]=slots.remove(at:i)}
            else if !slots.isEmpty {rects[url]=slots.removeFirst()}
        }
        needsDisplay=true
    }
    private func icon(_ r:NSRect)->NSRect { if isListMode {return NSRect(x:treeIconX(r),y:r.minY+3,width:20,height:20)}; return NSRect(x:r.midX-size/2,y:r.minY+4,width:size,height:size) }
    override func draw(_ dirtyRect:NSRect) {
        NSColor(white:0.5,alpha:1.0/255.0).setFill()
        dirtyRect.fill(using:.copy)
        let shadow=NSShadow()
        shadow.shadowBlurRadius=3; shadow.shadowColor=NSColor.black; shadow.shadowOffset=NSSize(width:0,height:-1)
        let style=NSMutableParagraphStyle()
        style.alignment = .center; style.lineBreakMode = .byTruncatingMiddle
        let attrs:[NSAttributedString.Key:Any]=[.font:NSFont.systemFont(ofSize:12,weight:.medium),.foregroundColor:NSColor.white,.shadow:shadow,.paragraphStyle:style]
        if isListMode {drawList(attrs)} else {
        for url in urls {
            guard let r=rects[url],r.intersects(dirtyRect) else {continue}
            if selection.contains(url) || targetFolder == url {
                let target = targetFolder == url
                let tile=NSBezierPath(roundedRect:r.insetBy(dx:2,dy:2),xRadius:9,yRadius:9)
                (target ? NSColor.controlAccentColor.withAlphaComponent(0.55) : NSColor.white.withAlphaComponent(0.2)).setFill()
                tile.fill()
                NSColor.white.withAlphaComponent(target ? 0.95 : 0.44).setStroke()
                tile.lineWidth=target ? 2.5 : 1
                tile.stroke()
            }
            NSWorkspace.shared.icon(forFile:url.path).draw(in:icon(r),from:.zero,operation:.sourceOver,fraction:cutSet.contains(url) ? 0.4 : 1,respectFlipped:true,hints:nil)
            if url==editingURL {continue}
            (url.lastPathComponent as NSString).draw(in:NSRect(x:r.minX+3,y:r.minY+size+9,width:r.width-6,height:32),withAttributes:attrs)
        }
        }
        if let r=rubber {
            NSColor.white.withAlphaComponent(0.14).setFill(); r.fill()
            NSColor.white.withAlphaComponent(0.65).setStroke(); NSBezierPath(rect:r).stroke()
        }
        drawNavigation(attrs)
        let overlayArea=isListMode ? listFrame : bounds
        if let state=pendingActions.last {
            let badge=NSRect(x:overlayArea.midX-145,y:overlayArea.maxY-88,width:290,height:42)
            NSColor.black.withAlphaComponent(0.8).setFill()
            NSBezierPath(roundedRect:badge,xRadius:15,yRadius:15).fill()
            (state.label as NSString).draw(in:badge.insetBy(dx:6,dy:12),withAttributes:attrs)
        }
        if (!isListMode && pages>1) || failed {
            let s=failed ? "无法访问文件夹 · 请从菜单栏重新选择" : "第 \(page+1) / \(pages) 页 · Page Up / Down 翻页"
            (s as NSString).draw(in:NSRect(x:overlayArea.midX-170,y:isListMode ? listContent.maxY-22 : canvasHeight-22,width:340,height:20),withAttributes:attrs)
        }
    }
    private func item(_ p:NSPoint)->URL? {
        if isListMode {
            guard listContent.contains(p) else{return nil}
            let i=Int((p.y-listTop+scrollY)/rowHeight)
            return urls.indices.contains(i) ? urls[i] : nil
        }
        return urls.reversed().first{rects[$0]?.contains(p)==true} }
    private func focus() { NSApp.activate(ignoringOtherApps:true); window?.makeKey(); window?.makeFirstResponder(self) }
    override func mouseDown(with e:NSEvent) {
        cancelPendingRename()
        // Record both endpoints of the drag in the same screen coordinate space.
        let screenPointer = screenPoint(for:e)
        if movingPanel {stopMovingPanel()}
        if gestureWorkspace != nil {finishPanelResize()}
        let localPointer = convert(e.locationInWindow, from: nil)
        focus()
        start = localPointer
        screenDragStart = screenPointer
        finishColumnResize()
        resizeSide=0;resizeBottom=false;resizeTop=false;headerClick=false
        pressed=nil;rubber=nil;headerSource=nil;headerDestination=nil
        clearListSelectionOnClick = false
        if isListMode {
            resizeStart=actualPanelFrame
            if let edge=edges.first(where:{$0.rect.contains(start)}) {
                gestureWorkspace=listWorkspace
                resizeSide=edge.side;resizeTop=edge.vertical<0;resizeBottom=edge.vertical>0
                needsDisplay=true
                return
            }
        }
        if handleCrumb(start,event:e) {return}
        if isListMode,listFrame.contains(start),start.y<listTop {
            if e.modifierFlags.contains(.option) {
                gestureWorkspace=listWorkspace
                movingPanel=true
                NSCursor.closedHand.push();needsDisplay=true;return
            }
            if beginColumnResize(at:start) {return}
            headerClick=true
            pressed=nil
            headerSource=headerSlot(start.x);headerDestination=nil
            return
        }
        pressed=item(start)
        original=e.modifierFlags.intersection([.command,.shift]).isEmpty ? [] : selection
        if let u=pressed {
            if isListMode,expandable.contains(u),let row=rects[u],disclosureRect(row).contains(start) {
                pressed=nil
                if e.clickCount==1 {toggleBranch(u)}
                return
            }
            keyboardItem=u
            if e.clickCount==2 {
                selection=[u];anchor=u;pressed=nil
                needsDisplay=true
                openItem(u)
                return
            }
            if (!isListMode || !hiddenColumns.contains(0)),e.clickCount==1,selection==[u],e.modifierFlags.intersection([.command,.shift,.option,.control]).isEmpty,
               let r=rects[u], nameHit(start,in:r) {renameCandidate=u}
            if e.modifierFlags.contains(.command) { selection.formSymmetricDifference([u]) }
            else if isListMode,e.modifierFlags.contains(.shift),let a=anchor,let begin=urls.firstIndex(of:a),let end=urls.firstIndex(of:u) {selection=Set(urls[min(begin,end)...max(begin,end)])}
            else if e.modifierFlags.contains(.shift) { selection.insert(u) }
            else if !selection.contains(u) { selection=[u] }
            if !e.modifierFlags.contains(.shift) {anchor=u}
        } else if isListMode {
            clearListSelectionOnClick = e.modifierFlags.intersection([.command, .shift]).isEmpty
        } else {
            selection = original
        }
        needsDisplay=true
    }
    override func mouseDragged(with e:NSEvent) {
        cancelPendingRename()
        clearListSelectionOnClick = false
        let p=convert(e.locationInWindow,from:nil)
        if movingPanel || resizeSide != 0 || resizeBottom || resizeTop {
            trackPanel(e)
            return
        }
        if let drag=resizingColumn {
            let delta=(p.x-start.x)*drag.scale
            let epsilon=min(drag.sum/2,0.001)
            let left=max(epsilon,min(drag.sum-epsilon,drag.startLeft+delta))
            columnWeights[drag.left]=left
            columnWeights[drag.right]=drag.sum-left
            updateEditor();needsDisplay=true;return
        }
        if headerClick {
            if abs(p.x-start.x)>4 || headerDestination != nil {headerDestination=headerSlot(p.x);needsDisplay=true}
            return
        }
        if let u=pressed {
            guard selection.contains(u),hypot(p.x-start.x,p.y-start.y)>4 else {return}
            let items=transferSelection.compactMap { url -> NSDraggingItem? in
                guard let r=rects[url] else {return nil}
                let d=NSDraggingItem(pasteboardWriter:url as NSURL)
                d.setDraggingFrame(icon(r),contents:NSWorkspace.shared.icon(forFile:url.path))
                return d
            }
            if !items.isEmpty { beginDraggingSession(with:items,event:e,source:self) }
        } else if !isListMode {
            let r=NSRect(x:min(p.x,start.x),y:min(p.y,start.y),width:abs(p.x-start.x),height:abs(p.y-start.y))
            rubber=r; selection=original.union(rects.filter{$0.value.intersects(r)}.keys); needsDisplay=true
        }
    }
    override func mouseUp(with e:NSEvent) {
        if clearListSelectionOnClick {
            selection.removeAll()
            anchor = nil
            keyboardItem = nil
            clearListSelectionOnClick = false
        }
        if gestureWorkspace != nil && liveResizeFrame != nil {trackPanel(e)}
        if movingPanel {stopMovingPanel();return}
        if resizingColumn != nil {finishColumnResize();return}
        if resizeSide != 0 || resizeBottom || resizeTop {
            finishPanelResize()
            pressed=nil;rubber=nil;headerClick=false;needsDisplay=true
            window?.invalidateCursorRects(for:self)
            return
        }
        if headerClick {
            defer {headerClick=false;headerSource=nil;headerDestination=nil;needsDisplay=true}
            var visible=visibleColumns
            guard let from=headerSource,visible.indices.contains(from) else{return}
            if let to=headerDestination,visible.indices.contains(to) {
                let id=visible.remove(at:from)
                visible.insert(id,at:to)
                var cursor=visible.makeIterator()
                order=order.map {hiddenColumns.contains($0) ? $0 : (cursor.next() ?? $0)}
                saveColumns()
            } else {
                let p=convert(e.locationInWindow,from:nil)
                if listFrame.contains(p),p.y<listTop,headerSlot(p.x)==from {sortBy(visible[from])}
            }
            return
        }
        if let u=pressed,e.modifierFlags.intersection([.command,.shift]).isEmpty {selection=[u]}
        if let u=renameCandidate,pressed==u,let r=rects[u],nameHit(convert(e.locationInWindow,from:nil),in:r){
            scheduleRename(u)
        }
        renameCandidate=nil
        pressed=nil; rubber=nil; needsDisplay=true
    }
    func draggingSession(_ session:NSDraggingSession, sourceOperationMaskFor context:NSDraggingContext)->NSDragOperation { context == .withinApplication ? [.move,.copy] : .copy }
    func draggingSession(_ session:NSDraggingSession, endedAt screenPoint:NSPoint, operation:NSDragOperation) { pressed=nil; targetFolder=nil; needsDisplay=true }
    private func files(_ pb:NSPasteboard)->[URL] {
        let objects = pb.readObjects(forClasses:[NSURL.self],options:[.urlReadingFileURLsOnly:true]) ?? []
        let urls = objects.compactMap { ($0 as? NSURL).map { $0 as URL } }.filter { $0.isFileURL }
        if !urls.isEmpty {return urls}
        let raw = (pb.pasteboardItems ?? []).compactMap { $0.string(forType:.fileURL) }.compactMap { URL(string:$0) }.filter { $0.isFileURL }
        if !raw.isEmpty {return raw}
        let names = pb.propertyList(forType:Self.legacyFiles) as? [String] ?? []
        return names.filter { $0.hasPrefix("/") }.map { URL(fileURLWithPath:$0) }
    }
    private func offer(_ sender:NSDraggingInfo)->NSDragOperation {
        if sender.draggingSource as? CanvasView === self { return .move }
        guard !failed,folder != nil,sender.draggingSourceOperationMask.contains(.move),
              sender.draggingPasteboard.availableType(from:Self.dropTypes) != nil else { return [] }
        return .move
    }
    override func draggingEntered(_ sender:NSDraggingInfo)->NSDragOperation {
        cancelPendingRename()
        let operation=draggingUpdated(sender)
        dropLog("entered op=\(operation.rawValue) mask=\(sender.draggingSourceOperationMask.rawValue) fileURL=\(sender.draggingPasteboard.types?.contains(.fileURL)==true) legacy=\(sender.draggingPasteboard.types?.contains(Self.legacyFiles)==true) ready=\(!failed && folder != nil)")
        return operation
    }
    override func draggingUpdated(_ sender:NSDraggingInfo)->NSDragOperation {
        let operation=offer(sender)
        let target = operation == .move && sender.draggingSource as? CanvasView === self ? eligibleFolder(at:convert(sender.draggingLocation,from:nil)) : nil
        if target != targetFolder {targetFolder=target; needsDisplay=true}
        return operation
    }
    override func prepareForDragOperation(_ sender:NSDraggingInfo)->Bool {
        let ready = !offer(sender).isEmpty
        dropLog("prepare ready=\(ready)")
        if !ready {targetFolder=nil; needsDisplay=true}
        return ready
    }
    override func draggingExited(_ sender:NSDraggingInfo?) { dropLog("exited"); targetFolder=nil; needsDisplay=true }
    override func draggingEnded(_ sender:NSDraggingInfo) { dropLog("ended"); targetFolder=nil; needsDisplay=true }
    override func performDragOperation(_ sender:NSDraggingInfo)->Bool {
        targetFolder=nil; needsDisplay=true
        let p=convert(sender.draggingLocation,from:nil)
        if sender.draggingSource as? CanvasView === self {
            if let target=eligibleFolder(at:p) {
                let sources=transferSelection
                guard !sources.isEmpty else {return false}
                dropLog("move count=\(sources.count)")
                ops.move(sources,to:target,done:feedback("移动",count:sources.count))
                return true
            }
            if isListMode {return false}
            for u in chosen {
                guard let r=rects[u] else {continue}
                let moved=bounded(NSPoint(x:r.minX+p.x-start.x,y:r.minY+p.y-start.y))
                positions[u.lastPathComponent]=[Double(moved.minX),Double(moved.minY)]
            }
            UserDefaults.standard.set(positions,forKey:key); arrange(); return true
        }
        guard !offer(sender).isEmpty, let root=folder else {return false}
        let incoming=files(sender.draggingPasteboard)
        dropLog("perform count=\(incoming.count)")
        guard !incoming.isEmpty else {
            DispatchQueue.main.async {
                let alert=NSAlert()
                alert.messageText="无法读取拖入的文件"
                alert.informativeText="请从访达拖入已下载的文件，或复制文件后在浮桌上粘贴。"
                NSApp.activate(ignoringOtherApps:true)
                alert.runModal()
            }
            return false
        }
        let destination=eligibleFolder(at:p,excludeSelection:false) ?? root
        let moved = ops.moveExternalDrop(incoming, to: destination)
        reload()
        return moved
    }
    override func rightMouseDown(with e:NSEvent) {
        cancelPendingRename()
        focus()
        let hit=convert(e.locationInWindow,from:nil)
        if isListMode,listFrame.contains(hit),hit.y<listTop {
            let menu = columnsMenu()
            menu.addItem(.separator())
            addListBackgroundItem(to: menu)
            NSMenu.popUpContextMenu(menu,with:e,for:self)
            return
        }
        if let u=item(convert(e.locationInWindow,from:nil)) {if !selection.contains(u){selection=[u]}} else {selection=[]}
        needsDisplay=true
        let m=NSMenu()
        func add(_ name:String,_ action:Selector) { let i=m.addItem(withTitle:name,action:action,keyEquivalent:"");i.target=self }
        if !parents.isEmpty {
            add("返回上一级",#selector(upDirectory));add("返回桌面",#selector(backToRoot))
            m.addItem(.separator())
        }
        if !selection.isEmpty {
            add("打开",#selector(openItems)); add("快速查看",#selector(quick)); add("在访达中显示",#selector(reveal)); add("复制",#selector(copyItems))
            if isListMode {
            add("剪切",#selector(cutItems))
            m.items.last?.keyEquivalent="x"
            m.items.last?.keyEquivalentModifierMask=[.command]
            add("移动到文件夹…",#selector(moveToFolder))
            m.items.last?.keyEquivalent="x"
            m.items.last?.keyEquivalentModifierMask=[.command,.shift]
            }
            add("拷贝文件路径",#selector(copyPaths))
            m.items.last?.keyEquivalent="c"
            m.items.last?.keyEquivalentModifierMask=[.command,.option]
            if selection.count==1 {add("重命名",#selector(renameItem))}
            add("移到废纸篓",#selector(discard));m.addItem(.separator())
        }
        checkCut()
        if isListMode && selection.isEmpty && !cutOrder.isEmpty {add("移动到文件夹…",#selector(moveToFolder))}
        if !files(.general).isEmpty {
            add(cutSet.isEmpty ? "粘贴项目" : "移动剪切的项目到此处",#selector(pasteItems))
            if isListMode && cutSet.isEmpty { add("移动项目到此处",#selector(moveClipboard)) }
        }
        add("新建文件夹",#selector(newFolder))
        m.addItem(.separator())
        add(isListMode ? "切换为图标" : "切换为列表",#selector(toggleListMode))
        if isListMode {
            m.addItem(withTitle:"显示列",action:nil,keyEquivalent:"").submenu=columnsMenu()
            addListBackgroundItem(to: m)
        }
        let sortMenu=NSMenu()
        for i in titles.indices {
            let item=sortMenu.addItem(withTitle:titles[i]+(i==sortIndex ? (descending ? "  ↓" : "  ↑") : ""),action:#selector(chooseSort(_:)),keyEquivalent:"")
            item.target=self; item.tag=i;item.state=i==sortIndex ? .on : .off
        }
        m.addItem(withTitle:"排序方式",action:nil,keyEquivalent:"").submenu=sortMenu
        if !isListMode { add("按名称整理",#selector(reset));add("放大图标",#selector(larger));add("缩小图标",#selector(smaller)) }
        add("刷新",#selector(reload))
        let serviceItem=appendThirdPartyActions(to:m,urls:chosen)
        NSMenu.popUpContextMenu(m,with:e,for:self)
        serviceItem?.submenu=nil
    }
    override func validRequestor(forSendType sendType:NSPasteboard.PasteboardType?,returnType:NSPasteboard.PasteboardType?)->Any? {
        if returnType==nil, !chosen.isEmpty, let type=sendType, CanvasView.serviceTypes.contains(type) {return self}
        return super.validRequestor(forSendType:sendType,returnType:returnType)
    }
    @objc func writeSelection(to pasteboard:NSPasteboard,types:[NSPasteboard.PasteboardType])->Bool {
        writeServiceSelection(chosen,to:pasteboard,types:types)
    }
    @objc private func openItems(){
        let targets=chosen
        if targets.count==1,let u=targets.first {openItem(u);return}
        for u in targets {openWithSystem(u)}
    }
    @objc private func quick(){if !selection.isEmpty {ops.preview(chosen)}}
    @objc private func reveal(){NSWorkspace.shared.activateFileViewerSelecting(chosen)}
    @objc private func copyPaths(){
        let paths=chosen.map{$0.standardizedFileURL.path}
        guard !paths.isEmpty else{return}
        let board=NSPasteboard.general
        board.clearContents()
        let ok=board.setString(paths.joined(separator:"\n"),forType:.string)
        showFileMessage(ok ? "已拷贝 "+String(paths.count)+" 条文件路径" : "无法写入剪贴板")
    }
    private struct CutIdentity:Equatable {
        let device:dev_t
        let inode:ino_t
        init?(_ u:URL){
            var metadata=stat()
            guard u.isFileURL,u.path != "/",lstat(u.path,&metadata)==0 else{return nil}
            device=metadata.st_dev;inode=metadata.st_ino
        }
    }
    private var cutItemsByURL=[URL:CutIdentity]()
    private var cutOrder=[URL]()
    private var cutSet=Set<URL>()
    private var cutGeneration:Int?
    private var cutTimer:Timer?
    private var movingGeneration:Int?
    private func forgetCut(){
        cutTimer?.invalidate();cutTimer=nil
        cutItemsByURL.removeAll();cutOrder=[];cutSet=[];cutGeneration=nil;needsDisplay=true
    }
    private func checkCut(){
        guard let generation = cutGeneration else { return }
        if generation != NSPasteboard.general.changeCount {
            forgetCut()
            return
        }
        guard movingGeneration != generation else { return }
        let remaining = cutOrder.filter { url in
            var metadata = stat()
            if lstat(url.path, &metadata) != 0 {
                // A temporary access error is not evidence that Finder moved the file.
                return errno != ENOENT && errno != ENOTDIR
            }
            guard let original = cutItemsByURL[url] else { return false }
            return original.device == metadata.st_dev && original.inode == metadata.st_ino
        }
        guard remaining.count != cutOrder.count else { return }
        if remaining.isEmpty {
            forgetCut()
        } else {
            cutOrder = remaining
            cutSet = Set(remaining)
            cutItemsByURL = cutItemsByURL.filter { cutSet.contains($0.key) }
        }
        reload()
    }
    private func writeFileClipboard(_ urls:[URL],cut:Bool){
        guard !urls.isEmpty else{return}
        var identities=[URL:CutIdentity]()
        if cut {
            for url in urls {
                guard let value=CutIdentity(url) else {showFileMessage("无法确认原文件，请刷新后重试");return}
                identities[url]=value
            }
        }
        forgetCut()
        let board=NSPasteboard.general
        board.clearContents()
        guard board.writeObjects(urls as [NSURL]) else {showFileMessage("无法写入剪贴板");return}
        guard cut else{return}
        cutGeneration=board.changeCount;cutItemsByURL=identities;cutOrder=urls;cutSet=Set(urls)
        cutTimer=Timer.scheduledTimer(withTimeInterval:0.45,repeats:true){[weak self] _ in self?.checkCut()}
        needsDisplay=true
    }
    @objc private func cutItems(){
        guard isListMode else{return}
        let files=transferSelection
        guard !files.isEmpty else{return}
        writeFileClipboard(files,cut:true)
        if cutOrder==files {showFileMessage("已剪切 "+String(files.count)+" 项。浮桌 ⌘V，访达 ⌥⌘V")}
    }
    @objc private func copyItems(){writeFileClipboard(transferSelection,cut:false)}
    @objc private func pasteItems(){pasteClipboard(forceMove:false)}
    @objc private func moveClipboard(){pasteClipboard(forceMove:true)}
    @objc private func moveToFolder(){
        guard isListMode else{return}
        checkCut()
        let sources=selection.isEmpty ? cutOrder : transferSelection
        guard !sources.isEmpty else{showFileMessage("请先选择要移动的项目");return}
        let useCut=cutGeneration != nil && Set(sources)==cutSet
        let generation=cutGeneration
        var original=[URL:CutIdentity]()
        for source in sources {
            guard let id=CutIdentity(source), !useCut || cutItemsByURL[source]==id else {
                showFileMessage("源项目发生变化，请重新选择");return
            }
            original[source]=id
        }
        let panel=NSOpenPanel()
        panel.title="移动到文件夹"
        panel.message="为 "+String(sources.count)+" 个项目选择目标文件夹"
        panel.prompt="移动到此处";panel.canChooseDirectories=true;panel.canChooseFiles=false
        panel.allowsMultipleSelection=false;panel.canCreateDirectories=true
        NSApp.activate(ignoringOtherApps:true)
        guard panel.runModal() == .OK,let dest=panel.url else{return}
        guard sources.allSatisfy({ CutIdentity($0)==original[$0] }) else{
            showFileMessage("源项目发生变化，已停止移动");checkCut();return
        }
        if useCut {
            guard let g=generation,g==NSPasteboard.general.changeCount,g==cutGeneration,Set(sources)==cutSet else {
                checkCut();showFileMessage("剪切状态已更改，请重新选择项目");return
            }
            pasteClipboard(forceMove:true,overrideDestination:dest)
            return
        }
        let target=dest.standardizedFileURL.resolvingSymlinksInPath()
        let pending=sources.filter{$0.deletingLastPathComponent().standardizedFileURL.resolvingSymlinksInPath().path != target.path}
        guard !pending.isEmpty else{showFileMessage("项目已在此文件夹，未移动");return}
        let finish=feedback("移动",count:pending.count)
        ops.move(pending,to:dest){[weak self] in
            finish()
            self?.checkCut()
        }
    }
    private func pasteClipboard(forceMove:Bool,overrideDestination:URL?=nil){
        guard isListMode || !forceMove else{return}
        guard let root=folder else{return}
        checkCut()
        let board=NSPasteboard.general
        let generation=board.changeCount
        let internalCut=isListMode && cutGeneration==generation
        let incoming=internalCut ? cutOrder : files(board)
        guard !incoming.isEmpty,generation==board.changeCount else{return}
        let target=selection.count==1 ? chosen.first.flatMap(directory) : nil
        let destination:URL
        if let explicit=overrideDestination {
            destination=explicit
        } else if let selected=target {
            let identity=CutIdentity(selected)
            let isSource=incoming.contains { u in
                u.standardizedFileURL.path==selected.standardizedFileURL.path ||
                    (identity != nil && CutIdentity(u)==identity)
            }
            destination=isSource ? selected.deletingLastPathComponent() : selected
        } else {destination=root}
        guard internalCut || forceMove else {
            let done=feedback("复制",count:incoming.count)
            ops.paste(incoming,to:destination,moving:false){ _ in done() }
            return
        }
        guard generation != movingGeneration else {showFileMessage("移动正在进行中");return}
        var ids=[URL:CutIdentity]()
        for source in incoming {
            guard let id=CutIdentity(source),!internalCut || cutItemsByURL[source]==id else {
                showFileMessage("源项目有变化，请重新选择后剪切");return
            }
            ids[source]=id
        }
        let dest=destination.standardizedFileURL.resolvingSymlinksInPath()
        let siblings = overrideDestination == nil ? Set(incoming.filter{CanvasFiles.isSiblingFolder($0,in:dest)}) : []
        let actionable=incoming.filter {
            siblings.contains($0) || $0.deletingLastPathComponent().standardizedFileURL.resolvingSymlinksInPath().path != dest.path
        }
        guard !actionable.isEmpty else {showFileMessage("项目已在此文件夹，未移动");return}
        guard board.changeCount==generation else {checkCut();return}
        movingGeneration=generation
        let action=siblings.isEmpty ? "移动" : siblings.count==actionable.count ? "创建副本" : "粘贴"
        let done=feedback(action,count:actionable.count)
        let finish:([URL])->Void={ [weak self] completed in
            done()
            guard let self=self else{return}
            if self.movingGeneration==generation {self.movingGeneration=nil}
            guard board.changeCount==generation,!internalCut || self.cutGeneration==generation else {self.checkCut();return}
            let consumed=Set(completed.map{$0.standardizedFileURL.path})
            let remaining=incoming.filter { !consumed.contains($0.standardizedFileURL.path) }
            if remaining.isEmpty {
                self.forgetCut();board.clearContents()
            } else if remaining.count != incoming.count {
                guard remaining.allSatisfy({CutIdentity($0)==ids[$0]}) else {self.checkCut();return}
                self.writeFileClipboard(remaining,cut:internalCut)
                self.showFileMessage("仍有 "+String(remaining.count)+" 项未处理")
            }
        }
        if overrideDestination != nil {
            ops.move(actionable,to:destination) {
                finish(actionable.filter{CutIdentity($0) != ids[$0]})
            }
        } else {
            ops.paste(actionable,to:destination,moving:true,done:finish)
        }
    }
    @objc private func discard(){let entries=transferSelection;if !entries.isEmpty {ops.trash(entries,done:feedback("移到废纸篓",count:entries.count))}}
    @objc private func newFolder(){
        guard let root=folder else{return}
        for i in 1...9999 {
            let u=root.appendingPathComponent(i==1 ? "未命名文件夹" : "未命名文件夹 \(i)",isDirectory:true)
            do {try FileManager.default.createDirectory(at:u,withIntermediateDirectories:false);reload();selection=[u];needsDisplay=true;return}
            catch CocoaError.fileWriteFileExists {continue}
            catch {NSApp.presentError(error);return}
        }
    }
    @objc private func reset(){sortIndex=0;descending=true;sortBy(0)}
    private func resize(_ by:CGFloat){size=max(40,min(94,size+by));UserDefaults.standard.set(Double(size),forKey:"CanvasIconSize");selection=[];arrange()}
    @objc private func larger(){resize(8)}
    @objc private func smaller(){resize(-8)}
    override func performKeyEquivalent(with e:NSEvent)->Bool {
        cancelPendingRename()
        guard e.modifierFlags.contains(.command),window?.firstResponder === self else{return super.performKeyEquivalent(with:e)}
        if !isListMode && (e.keyCode==7 || (e.keyCode==9 && e.modifierFlags.contains(.option))) {return true}
        if e.keyCode==9 && e.modifierFlags.contains(.option){moveClipboard();return true}
        if e.keyCode==8 && e.modifierFlags.contains(.option) {copyPaths();return true}
        if e.keyCode==125 {openItems();return true}
        if e.keyCode==126 {upDirectory();return true}
        switch e.charactersIgnoringModifiers?.lowercased() {
        case "1":if isListMode {toggleListMode()}
        case "2":if !isListMode {toggleListMode()}
        case "c":if e.modifierFlags.contains(.option){copyPaths()}else{copyItems()}
        case "x":if e.modifierFlags.contains(.shift){moveToFolder()}else{cutItems()}
        case "v":if e.modifierFlags.contains(.option){moveClipboard()}else{pasteItems()}
        case "a":selection=Set(rects.keys);needsDisplay=true
        case "o":openItems()
        case "r":reload()
        case "n" where e.modifierFlags.contains(.shift):newFolder()
        default:if e.keyCode==51 {discard()} else {return super.performKeyEquivalent(with:e)}
        }
        return true
    }
    override func keyDown(with e:NSEvent){
        cancelPendingRename()
        switch e.keyCode {
        case 36,76,120:renameItem()
        case 49:quick()
        case 53:
            checkCut()
            if cutGeneration != nil {
                forgetCut()
                showFileMessage("已取消剪切标记")
            } else {selection=[];needsDisplay=true}
        case 123,124,125,126:navigate(e)
        case 116,121:
            let step=e.keyCode==116 ? -1 : 1
            if isListMode {scrollY += CGFloat(step)*listContent.height} else {page=min(pages-1,max(0,page+step));selection=[]}
            arrange()
        default:super.keyDown(with:e)
        }
    }
}

import CoreGraphics
@main struct GlobalCheck {
    static func main() {
        var count = 0
        for screen in [CGRect(x:0,y:0,width:1440,height:900),CGRect(x:-1280,y:-220,width:1280,height:720), CGRect(x:0,y:900,width:1920,height:1080)] {
            for x in [screen.minX+10,screen.midX,screen.maxX-16] {
                for y in [screen.minY+12,screen.midY,screen.maxY-34] {
                    let caret = CGRect(x:x,y:y,width:2,height:22)
                    let card = CGRect(x:x,y:y-40,width:300,height:35)
                    let left = min(x, screen.maxX-500)
                    let below = CGRect(x:left,y:y-80,width:490,height:74)
                    let above = CGRect(x:left,y:y+28,width:490,height:74)
                    for list in [[], [below], [above], [above,below], []] {
                        let frame = PredictionCardPlacement.avoidCandidates(card:card,caret:caret,screen:screen,candidates:list)
                        precondition(screen.contains(frame) && frame.size == card.size && !frame.intersects(caret))
                        precondition(list.allSatisfy { !frame.intersects($0) })
                        if list.isEmpty && y == screen.midY { precondition(frame.minY == caret.maxY + 18) }
                        count += 1
                    }
                }
            }
        }
        print(count, "passed")
    }
}

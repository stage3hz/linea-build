import Foundation

@main
struct CryptoFirstLaneCheck {
    static func main() {
        let lane = CryptoFirstLane()
        var order: [Int] = []
        lane.add { order.append(1); lane.add { order.append(3) } }
        lane.add { order.append(2) }
        precondition(lane.drain(limit: 0) == 0 && order.isEmpty)
        precondition(lane.drain(limit: 1) == 1 && order == [1])
        precondition(lane.drain() == 2 && order == [1, 2, 3])
        precondition(lane.drain() == 0)
        let many = CryptoFirstLane()
        var seen: [Int] = []
        DispatchQueue.concurrentPerform(iterations: 100) { i in many.add { seen.append(i) } }
        precondition(many.drain() == 8)
        while many.drain() > 0 {}
        precondition(seen.count == 100 && Set(seen) == Set(0..<100))
        print("Crypto priority lane: 5/5")
    }
}

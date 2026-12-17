import Darwin
import StardiveCore
import Foundation

/// `stardive settle-bench [N]`: N settles on the frontmost window's display (changes inside the frontmost window only),
/// read-only. Prints the settle times and the CPU this process used (user + system) per settle.
enum SettleBenchCommand {
    static func run(_ args: [String]) async -> Never {
        let count = args.first.flatMap(Int.init) ?? 50
        let desktop = LiveDesktop(stardivePID: getpid())
        guard let display = try? desktop.defaultDisplay() else {
            print("no display")
            exit(1)
        }
        _ = await desktop.settle(display: display.id)
        if let failure = desktop.changes.failure {
            print("the change stream didn't start on \(display.name): \(failure)")
            exit(1)
        }
        let before = cpuSeconds()
        let clock = ContinuousClock.now
        var settled: [Double] = []
        var capped = 0
        var ignored: [Int] = []
        for _ in 0..<count {
            switch await desktop.settle(display: display.id) {
            case .settled(let after, let n): settled.append(after); ignored.append(n)
            case .stillChanging(let n): capped += 1; ignored.append(n)
            case .unavailable(let why): print("unavailable: \(why)"); exit(1)
            case .waiting: break
            }
        }
        let wall = ContinuousClock.now - clock
        let cpu = cpuSeconds() - before
        let median = settled.sorted().dropFirst(settled.count / 2).first.map { Int($0 * 1000) }
        print("display \(display.name) (\(Int(display.frame.width))x\(Int(display.frame.height)) pt @\(display.scale)x): \(count) settles in \(wall)")
        print("hit the 1.5 s cap: \(capped)/\(count); median settle \(median.map { "\($0) ms" } ?? "-"); animation cells ignored per settle (median) \(ignored.sorted()[ignored.count / 2])")
        print("cpu \(String(format: "%.1f", cpu * 1000)) ms total, \(String(format: "%.2f", cpu * 1000 / Double(count))) ms per settle")
        let rects = desktop.changes.observedRects
        if rects.isEmpty {
            print("dirty rects: none delivered")
        } else {
            let maxX = rects.map(\.maxX).max() ?? 0, maxY = rects.map(\.maxY).max() ?? 0
            let widths = rects.map(\.width).sorted(), heights = rects.map(\.height).sorted()
            print("dirty rects (\(rects.count) sampled): extent up to \(Int(maxX))x\(Int(maxY)); median \(widths[widths.count / 2])x\(heights[heights.count / 2]); "
                  + "within the 64x40 output: \(rects.filter { $0.maxX <= 65 && $0.maxY <= 41 }.count)")
        }
        exit(0)
    }

    private static func cpuSeconds() -> Double {
        var usage = rusage()
        getrusage(RUSAGE_SELF, &usage)
        func seconds(_ t: timeval) -> Double { Double(t.tv_sec) + Double(t.tv_usec) / 1_000_000 }
        return seconds(usage.ru_utime) + seconds(usage.ru_stime)
    }
}

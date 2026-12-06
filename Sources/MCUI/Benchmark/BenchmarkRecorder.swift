import Foundation

/// Collects a run's measurements: every frame's gap, the main thread's awake time, this
/// process's CPU, and the diagnostics' counts once a second, each under the phase it
/// happened in. It does no timing of its own: the frame clock, the run-loop meter and the
/// diagnostics' second call in (so tests can drive it by hand).
@MainActor
final class BenchmarkRecorder {
    /// A phase's running totals.
    private struct Totals {
        var gaps: [Double] = []
        var busy = 0.0
        var cpu = 0.0
        var wall = 0.0
        var probe = ProbeCounts()
        /// The quiet stretch after the phase's last transition (`beginTail`).
        var tail: (wall: Double, cpu: Double, busy: Double)?
        var transitions: Int?
        var memory: BenchmarkMemory?
    }

    private(set) var phase: BenchmarkPhase = .setup
    /// In the phase's quiet tail: its time counts as `idleAfter`, not as the phase.
    private(set) var inTail = false
    /// The display's frame budget (seconds), from the last frame.
    private(set) var budget = 1.0 / 60
    private(set) var seconds: [BenchmarkSecond] = []
    private var order: [BenchmarkPhase] = []
    private var totals: [BenchmarkPhase: Totals] = [:]
    /// The current second's gaps and awake time.
    private var secondGaps: [Double] = []
    private var secondBusy = 0.0
    private var lastFrame: TimeInterval?
    /// When the phase and the second began: (wall time, CPU time), in seconds.
    private var phaseStart: (wall: Double, cpu: Double)
    private var secondStart: (wall: Double, cpu: Double)
    private let origin: Double
    private let now: () -> Double
    private let cpu: () -> Double
    private let memory: () -> BenchmarkMemory

    /// - Parameters:
    ///   - now: a monotonic clock, in seconds.
    ///   - cpu: this process's CPU time so far, in seconds (`ProcessCPU.seconds`).
    ///   - memory: this process's memory now (`ProcessMemory.sample`).
    init(now: @escaping () -> Double, cpu: @escaping () -> Double, memory: @escaping () -> BenchmarkMemory = ProcessMemory.sample) {
        self.now = now
        self.cpu = cpu
        self.memory = memory
        let start = (wall: now(), cpu: cpu())
        origin = start.wall
        phaseStart = start
        secondStart = start
    }

    /// The next phase begins; the last one's wall and CPU time are closed.
    func enter(_ next: BenchmarkPhase) {
        closePhase()
        phase = next
        lastFrame = nil
    }

    /// The phase's transitions are over: from now until the next phase, its time is the quiet
    /// after them (`idleAfter`), and `count` transitions share its CPU (`cpuMsPerTransition`).
    func beginTail(transitions count: Int) {
        closeStretch()
        if phase != .setup {
            // `closeStretch` has made the phase's totals.
            totals[phase]?.transitions = count
            if totals[phase]?.tail == nil { totals[phase]?.tail = (0, 0, 0) }
        }
        inTail = true
    }

    /// This process's memory now.
    func memoryNow() -> BenchmarkMemory {
        memory()
    }

    private func closePhase() {
        closeStretch()
        if phase != .setup {
            totals[phase]?.memory = memory()
            if !order.contains(phase) { order.append(phase) }
        }
        inTail = false
    }

    /// Adds the time since the last mark to the phase, or to its tail.
    private func closeStretch() {
        let wall = now()
        let used = cpu()
        if phase != .setup {
            var phaseTotals = totals[phase] ?? Totals()
            if inTail, let tail = phaseTotals.tail {
                phaseTotals.tail = (tail.wall + wall - phaseStart.wall, tail.cpu + used - phaseStart.cpu, tail.busy)
            } else {
                phaseTotals.wall += wall - phaseStart.wall
                phaseTotals.cpu += used - phaseStart.cpu
            }
            totals[phase] = phaseTotals
        }
        phaseStart = (wall, used)
    }

    /// A display-link frame at `timestamp` on a display with `budget` seconds per frame.
    /// The first frame of a phase only starts its clock.
    func noteFrame(at timestamp: TimeInterval, budget: TimeInterval) {
        self.budget = budget
        defer { lastFrame = timestamp }
        guard phase != .setup, !inTail, let last = lastFrame, timestamp > last else { return }
        let gap = timestamp - last
        totals[phase, default: Totals()].gaps.append(gap)
        secondGaps.append(gap)
    }

    /// The main thread was awake for `seconds`.
    func noteBusy(_ seconds: Double) {
        guard phase != .setup else { return }
        secondBusy += seconds
        if inTail {
            totals[phase]?.tail?.busy += seconds
        } else {
            totals[phase, default: Totals()].busy += seconds
        }
    }

    /// A second ends: its line, with what the probe counted in it (nil while diagnostics
    /// count nothing).
    func endSecond(probe: ProbeCounts?) {
        let wall = now()
        let used = cpu()
        let elapsed = max(wall - secondStart.wall, 0.001)
        if phase != .setup {
            let counts = probe ?? ProbeCounts()
            totals[phase, default: Totals()].probe = totals[phase, default: Totals()].probe.adding(counts)
            seconds.append(BenchmarkSecond(
                t: FrameStats.rounded(wall - origin), phase: phase, frames: .of(secondGaps, budget: budget),
                mainBusyMs: FrameStats.ms(secondBusy), cpuPercent: FrameStats.rounded((used - secondStart.cpu) * 100 / elapsed),
                probe: counts))
        }
        secondGaps = []
        secondBusy = 0
        secondStart = (wall, used)
    }

    /// The phases measured, in the order they ran (closing the current one).
    func summaries() -> [BenchmarkPhaseSummary] {
        closePhase()
        return order.compactMap { phase in totals[phase].map { summary(phase, $0) } }
    }

    private func summary(_ phase: BenchmarkPhase, _ phaseTotals: Totals) -> BenchmarkPhaseSummary {
        let wall = max(phaseTotals.wall, 0.001)
        var summary = BenchmarkPhaseSummary(
            phase: phase, seconds: FrameStats.rounded(phaseTotals.wall), frames: .of(phaseTotals.gaps, budget: budget),
            mainBusyMsPerSecond: FrameStats.rounded(phaseTotals.busy * 1_000 / wall),
            cpuPercent: FrameStats.rounded(phaseTotals.cpu * 100 / wall), probe: phaseTotals.probe)
        summary.memory = phaseTotals.memory
        if let count = phaseTotals.transitions, count > 0 {
            summary.transitions = count
            summary.cpuMsPerTransition = FrameStats.ms(phaseTotals.cpu / Double(count))
        }
        if let tail = phaseTotals.tail {
            let tailWall = max(tail.wall, 0.001)
            summary.idleAfter = BenchmarkIdle(
                seconds: FrameStats.rounded(tail.wall), cpuPercent: FrameStats.rounded(tail.cpu * 100 / tailWall),
                mainBusyMsPerSecond: FrameStats.rounded(tail.busy * 1_000 / tailWall))
        }
        return summary
    }
}

/// This process's CPU time (user and system, every thread), in seconds.
enum ProcessCPU {
    static func seconds() -> Double {
        var usage = rusage()
        getrusage(RUSAGE_SELF, &usage)
        return interval(usage.ru_utime) + interval(usage.ru_stime)
    }

    static func interval(_ value: timeval) -> Double {
        Double(value.tv_sec) + Double(value.tv_usec) / 1_000_000
    }
}

/// This process's memory: resident now and at its peak (`mach_task_basic_info`), and its
/// footprint (`task_vm_info.phys_footprint`, what Activity Monitor shows as Memory).
enum ProcessMemory {
    static func sample() -> BenchmarkMemory {
        var basic = mach_task_basic_info()
        var basicCount = mach_msg_type_number_t(MemoryLayout<mach_task_basic_info>.size / MemoryLayout<natural_t>.size)
        let basicResult = withUnsafeMutablePointer(to: &basic) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(basicCount)) {
                task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), $0, &basicCount)
            }
        }
        var vm = task_vm_info_data_t()
        var vmCount = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let vmResult = withUnsafeMutablePointer(to: &vm) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(vmCount)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &vmCount)
            }
        }
        return BenchmarkMemory(
            residentMB: reading(basicResult, basic.resident_size), peakResidentMB: reading(basicResult, basic.resident_size_max),
            footprintMB: reading(vmResult, vm.phys_footprint))
    }

    /// The bytes in MB, or 0 when `task_info` failed.
    static func reading(_ result: kern_return_t, _ bytes: UInt64) -> Double {
        result == KERN_SUCCESS ? megabytes(bytes) : 0
    }

    static func megabytes(_ bytes: UInt64) -> Double {
        FrameStats.rounded(Double(bytes) / 1_048_576)
    }
}

/// A monotonic clock in seconds.
enum MonotonicClock {
    static func seconds() -> Double {
        Double(clock_gettime_nsec_np(CLOCK_UPTIME_RAW)) / 1_000_000_000
    }
}

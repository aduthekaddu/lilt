import Foundation

enum Clock {
    private static let timebase: mach_timebase_info_data_t = {
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        return info
    }()

    static func seconds(fromMach ticks: UInt64) -> Double {
        Double(ticks) * Double(timebase.numer) / Double(timebase.denom) / 1_000_000_000
    }

    static func now() -> Double {
        seconds(fromMach: mach_absolute_time())
    }

    static func sleep(until deadline: Double) {
        while true {
            let remaining = deadline - now()
            if remaining <= 0 { return }
            if remaining > 0.004 {
                usleep(useconds_t((remaining - 0.002) * 1_000_000))
            }
        }
    }
}

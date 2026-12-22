import Foundation

// 11.0.0: Play Stats became the Activity tab (ActivityScreen.swift).

/// "12h 30m", "45m", or "0m".
func formatHours(_ seconds: Double) -> String {
    let total = Int(seconds)
    let hours = total / 3600
    let minutes = (total % 3600) / 60
    return hours > 0 ? "\(hours)h \(minutes)m" : "\(minutes)m"
}

import Foundation

public enum DialogChoice {
    public static func defaultIndex(_ request: JSON) -> Int {
        let options = request["options"].array.compactMap(\.string)
        // Omp's approval choices may list persistent directory grants before this-call approval.
        if options.contains("Deny") {
            if let once = options.firstIndex(of: "Approve Once") { return once }
            if let once = options.firstIndex(of: "Approve") { return once }
        }
        return min(max(0, request["initialIndex"].integer ?? 0), max(0, options.count - 1))
    }
}

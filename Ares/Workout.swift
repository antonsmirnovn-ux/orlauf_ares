import Foundation

enum Effort: String, Codable, Hashable {
    case easy, steady, tempo

    var title: String {
        switch self {
        case .easy: return "Легко"
        case .steady: return "Ровно"
        case .tempo: return "Тяжелее"
        }
    }
}

struct Segment: Decodable, Equatable {
    var durationSeconds: Int
    let effort: Effort
    let phase: String

    var title: String {
        switch phase {
        case "warmup": return "Разминка"
        case "cooldown": return "Заминка"
        default: return effort.title
        }
    }
}

struct Workout: Decodable, Identifiable {
    let id: String
    let template: String
    let title: String
    let durationMinutes: Int
    let intensity: String
    var segments: [Segment]

    var durationSeconds: Int { segments.reduce(0) { $0 + $1.durationSeconds } }
}

struct Catalog: Decodable {
    let presetDurationMinutes: [Int]
    let workouts: [Workout]

    static func load() throws -> Catalog {
        guard let url = Bundle.main.url(forResource: "orlauf-ares-workouts", withExtension: "json") else {
            throw CocoaError(.fileNoSuchFile)
        }
        return try JSONDecoder().decode(Catalog.self, from: Data(contentsOf: url))
    }

    func options(minutes: Int) -> [Workout] {
        guard let preset = presetDurationMinutes.filter({ $0 <= minutes }).max() else { return [] }
        return workouts.filter { $0.durationMinutes == preset }.map { workout in
            var adjusted = workout
            if let index = adjusted.segments.firstIndex(where: { $0.phase == "durationFill" }) {
                adjusted.segments[index].durationSeconds += (minutes - preset) * 60
            }
            return adjusted
        }
    }
}

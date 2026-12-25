import Foundation

/// What the Lugipod lesson page (MeetingRoom.tsx) tells the app, via `webkit.messageHandlers.lugipod.postMessage(...)`.
enum BridgeMessage: Equatable {
    case startCall(kind: String, ref: String)
    case endCall
    /// The student left the lesson (or the teacher ended it): the app asks how it was. `leftEarly` = they left before it was over.
    case lessonLeft(leftEarly: Bool, teacherName: String?)
    /// Close the lesson screen.
    case closeRoom
    /// The lesson's state, sent whenever it changes (app build 133+ asks for it with "LugipodStudentApp/2"): "waiting" | "live" |
    /// "review" | "ended", and when it ends (device clock, epoch ms; only while live), so the time left is drawn on the video.
    case session(status: String, endsAt: Date?)
    /// The step-by-step solution the teacher is showing the room (nil = none): the app slides the page in when one starts.
    case sharedSolution(questionId: String?, step: Int)
    /// The feed asks for one of the app's own screens ("home" = the lessons, "lugichat").
    case openTab(String)
    /// A small buzz: "light" | "success" | "warning" (the feed: right, wrong, saved, the day's goal).
    case haptic(String)
    /// The feed's page now on screen is light at its top (a question on yellow, a clip on paper): the clock and the battery turn dark.
    case pageTop(light: Bool)

    init?(body: Any) {
        guard let dict = body as? [String: Any], let type = dict["type"] as? String else { return nil }
        switch type {
        case "startCall":
            guard let kind = dict["kind"] as? String, ["lesson", "sos"].contains(kind),
                  let ref = dict["ref"] as? String, !ref.isEmpty else { return nil }
            self = .startCall(kind: kind, ref: ref)
        case "endCall": self = .endCall
        case "closeRoom": self = .closeRoom
        case "lessonLeft": self = .lessonLeft(leftEarly: (dict["leftEarly"] as? Bool) ?? false, teacherName: dict["teacherName"] as? String)
        case "session":
            let ms = (dict["endsAt"] as? NSNumber)?.doubleValue
            self = .session(status: (dict["status"] as? String) ?? "waiting", endsAt: ms.map { Date(timeIntervalSince1970: $0 / 1000) })
        case "sharedSolution":
            let q = dict["questionId"] as? String
            self = .sharedSolution(questionId: (q?.isEmpty ?? true) ? nil : q, step: (dict["step"] as? NSNumber)?.intValue ?? 0)
        case "openTab":
            guard let tab = dict["tab"] as? String, ["home", "lugichat"].contains(tab) else { return nil }
            self = .openTab(tab)
        case "haptic":
            guard let style = dict["style"] as? String, ["light", "success", "warning"].contains(style) else { return nil }
            self = .haptic(style)
        case "pageTop":
            guard let light = dict["light"] as? Bool else { return nil }
            self = .pageTop(light: light)
        default: return nil
        }
    }
}

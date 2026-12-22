import Testing
import Foundation
@testable import PerchCore

/// A home folder with Claude Duet's group container, in the shapes its app writes (Claude Duet 1.261214).
private final class DuetHome {
    let url: URL
    let now = Date()
    let account = "11111111-2222-3333-4444-555555555555", org = "66666666-7777-8888-9999-000000000000"
    private var prefs: [String: Any] = [:]
    init() {
        url = FileManager.default.temporaryDirectory.appendingPathComponent("perch-duet-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }
    deinit { try? FileManager.default.removeItem(at: url) }

    var scanner: SessionScanner { SessionScanner(home: url, desktop: DesktopSessions(root: url.appendingPathComponent("none"))) }
    private var container: URL { DuetStore.container(home: url) }
    private var prefix: String { "com-anthropic-aibo-macOS-account-\(account)/org/\(org)/" }
    func iso(_ ago: TimeInterval) -> String {
        let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f.string(from: now.addingTimeInterval(-ago))
    }

    func channel(_ id: String, _ name: String, topic: String, icon: String, color: String, ago: TimeInterval, archived: Bool = false) -> [String: Any] {
        ["id": id, "name": name, "topic": topic, "line": topic, "icon": icon, "color": color, "made_at": iso(86_400 * 3), "last_message_at": iso(ago),
         "is_archived": archived, "is_owned": true, "may_be_shared": false]
    }
    /// Duet keeps its lists as JSON data inside the plist, with other keys beside them that Perch has no use for.
    func write(channels: [[String: Any]], main: String? = nil, seen: [String: String] = [:], open: String? = nil) {
        prefs[prefix + "Aibo-Channels-Kept"] = try! JSONSerialization.data(withJSONObject: channels)
        if let main {
            prefs[prefix + "Aibo-Agents"] = try! JSONSerialization.data(withJSONObject: [["id": "default", "channelId": main, "name": "Aibo",
                "channelCreatedAt": now.addingTimeInterval(-86_400 * 9).timeIntervalSinceReferenceDate, "look": ["tint": "clay", "character": "spark"]]])
        }
        prefs[prefix + "Aibo-Channel-Chats-Seen"] = try! JSONSerialization.data(withJSONObject: seen.map { ["channel": $0.key, "message": $0.value] })
        if let open { prefs[prefix + "Aibo-Channel"] = open }
        prefs["Aibo-Device-Tool-Server-Suffix"] = "not-read"
        let dir = container.appendingPathComponent("Library/Preferences")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let data = try! PropertyListSerialization.data(fromPropertyList: prefs, format: .binary, options: 0)
        try! data.write(to: dir.appendingPathComponent("Q6L2SF6YDW.com.anthropic.aibo.macOS.v2.plist"))
    }
    /// A channel's words: (sender, text, seconds ago). Each message's id is the channel's with its index.
    func words(_ id: String, _ messages: [(String, String, TimeInterval)]) {
        let dir = container.appendingPathComponent("Library/Application Support/com.anthropic.aibo.macOS/accounts/\(account)/claude.ai/orgs/\(org)/aibo-threads")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let rows = messages.enumerated().map { i, m -> [String: Any] in
            var r: [String: Any] = ["uuid": "cmsg_\(id)\(i)", "index": i, "sender": m.0, "created_at": iso(m.2), "updated_at": iso(m.2), "attachments": [], "files": [],
                                    "content": [["type": "text", "text": m.1, "is_closed": true, "citations": [], "chat_links": []]]]
            if m.0 == "assistant" { r["stop_reason"] = "end_turn" }
            return r
        }
        try! JSONSerialization.data(withJSONObject: ["conversation_id": id, "format_version": 1, "messages": rows]).write(to: dir.appendingPathComponent(id + ".json"))
    }
}

@Suite struct DuetScanTests {
    @Test func aChannelIsARowWithItsNameTopicIconAndWords() {
        let home = DuetHome()
        home.write(channels: [home.channel("chan_gym", "gym", topic: "Training plan, workouts and progress", icon: "Aibo2_heart", color: "mineral", ago: 300)])
        home.words("chan_gym", [("human", "Log today: bench 60 for 3 by 8.", 400), ("assistant", "Logged: bench press 60 kg, 3 sets of 8. Leg day moves to Thursday.", 300)])
        let found = home.scanner.duet(limit: 10, now: home.now)
        #expect(found.count == 1)
        let p = found[0].project
        #expect(p.id == "duet:chan_gym"); #expect(p.app == "duet"); #expect(p.topic == "gym")
        #expect(p.headline == "Training plan, workouts and progress")
        #expect(p.avatar == "duet:heart:mineral")
        #expect(p.status.kind == "done"); #expect(p.status.text == "Claude Duet replied")
        #expect(p.said?.contains("Leg day moves to Thursday") == true); #expect(p.asked?.contains("bench 60") == true)
        // Not read in Duet yet: it is news.
        #expect(p.focusedAt == nil)
    }

    @Test func aReplyYouReadInDuetIsNotNews() {
        let home = DuetHome()
        home.write(channels: [home.channel("chan_gym", "gym", topic: "", icon: "Aibo2_heart", color: "mineral", ago: 300)], seen: ["chan_gym": "cmsg_chan_gym1"])
        home.words("chan_gym", [("human", "Log it.", 400), ("assistant", "Logged. Want me to move leg day?", 300)])
        let p = home.scanner.duet(limit: 10, now: home.now)[0].project
        #expect(p.focusedAt != nil); #expect(p.status.kind == "done")
    }

    @Test func anUnreadReplyThatAsksWaitsForYou() {
        let home = DuetHome()
        home.write(channels: [home.channel("chan_biz", "business", topic: "Clients", icon: "Aibo2_briefcase", color: "heather", ago: 120)], seen: ["chan_biz": "cmsg_chan_biz0"])
        home.words("chan_biz", [("human", "Draft the proposal.", 200), ("assistant", "The proposal is drafted. What price should I put in?", 120)])
        let p = home.scanner.duet(limit: 10, now: home.now)[0].project
        #expect(p.status.kind == "attention"); #expect(p.status.text == "Claude Duet is waiting for you"); #expect(p.headline == "Answer it in Claude Duet")
        #expect(p.ask == nil)
    }

    @Test func youWroteLastSoItIsAtWorkForAWhile() {
        let home = DuetHome()
        home.write(channels: [home.channel("chan_a", "money", topic: "", icon: "Aibo2_dollarSign", color: "cactus", ago: 9000),
                              home.channel("chan_b", "old", topic: "", icon: "Aibo2_plane", color: "cornflower", ago: 9000)])
        home.words("chan_a", [("assistant", "Done.", 9000), ("human", "And the rent?", 30)])
        home.words("chan_b", [("assistant", "Done.", 9000), ("human", "And the visa?", 3600)])
        let found = home.scanner.duet(limit: 10, now: home.now).map(\.project)
        // The words are newer than the list's own time: they place the channel.
        #expect(found.map(\.topic) == ["money", "old"])
        #expect(found[0].status.kind == "running"); #expect(found[1].status.kind == "done")
    }

    @Test func theMainChannelIsEverythingAndArchivedOnesAreLeftOut() {
        let home = DuetHome()
        home.write(channels: [home.channel("chan_gone", "gone", topic: "", icon: "Aibo2_heart", color: "rose", ago: 60, archived: true)], main: "chan_main", open: "chan_main")
        home.words("chan_main", [("human", "Morning.", 700), ("assistant", "Morning. Two things today.", 650)])
        let found = home.scanner.duet(limit: 10, now: home.now).map(\.project)
        #expect(found.map(\.topic) == ["Everything"])
        #expect(found[0].avatar == nil)
        #expect(DuetStore(container: DuetStore.container(home: home.url)).open() == "chan_main")
    }

    @Test func aChannelNeverOpenedHereHasNoWordsButIsListed() {
        let home = DuetHome()
        home.write(channels: [home.channel("chan_x", "mh-2027", topic: "The plan for 2027", icon: "Aibo2_checklist", color: "rose", ago: 600)], main: "chan_main")
        let found = home.scanner.duet(limit: 10, now: home.now).map(\.project)
        // The main channel has no time of its own without words, so it is not listed.
        #expect(found.map(\.topic) == ["mh-2027"])
        #expect(found[0].context == ""); #expect(found[0].said == nil); #expect(found[0].status.text == "Claude Duet replied")
    }

    @Test func noDuetMeansNoRows() {
        #expect(DuetHome().scanner.duet(limit: 10).isEmpty)
    }

    @Test func duetInFrontIsTheChannelItsWindowNames() {
        let home = DuetHome()
        home.write(channels: [home.channel("chan_a", "gym", topic: "", icon: "Aibo2_heart", color: "mineral", ago: 60),
                              home.channel("chan_b", "money", topic: "", icon: "Aibo2_dollarSign", color: "cactus", ago: 90)])
        let ps = home.scanner.duet(limit: 10, now: home.now).map(\.project)
        #expect(Focus.inDuet(ps, shown: "money").sure == ["duet:chan_b"])
        #expect(Focus.inDuet(ps, shown: nil) == ([], ["duet:chan_a", "duet:chan_b"]))
        #expect(Focus.inDuet(ps, shown: "Tasks").sure.isEmpty)
    }
}

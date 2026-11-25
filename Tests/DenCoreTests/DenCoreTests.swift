import XCTest
@testable import DenCore

final class StatusTests: XCTestCase {
    func ev(_ name: String, _ payload: String = "{}") -> HookEvent {
        HookEvent.parse(line: #"{"agent":"claude","event":"\#(name)","ts":1000,"payload":\#(payload)}"#)!
    }

    func testClaudeTurnLifecycle() {
        var a = SessionActivity()
        a.apply(ev("SessionStart", #"{"session_id":"abc","cwd":"/tmp/x"}"#))
        XCTAssertEqual(a.status, .idle)
        XCTAssertEqual(a.agentSessionId, "abc")
        XCTAssertEqual(a.cwd, "/tmp/x")
        a.apply(ev("UserPromptSubmit", #"{"prompt":"fix the bug"}"#))
        XCTAssertEqual(a.status, .thinking)
        a.apply(ev("PreToolUse", #"{"tool_name":"Edit","tool_input":{"file_path":"/a/b/Session.swift"}}"#))
        XCTAssertEqual(a.status, .working)
        XCTAssertEqual(a.detail, "Edit · Session.swift")
        a.apply(ev("PostToolUse", #"{"tool_name":"Edit"}"#))
        XCTAssertEqual(a.status, .thinking)
        let eff = a.apply(ev("Stop", #"{"last_assistant_message":"Fixed it.\nMore"}"#))
        XCTAssertEqual(a.status, .done)
        XCTAssertEqual(eff, .turnFinished(message: "Fixed it.\nMore"))
        XCTAssertEqual(a.detail, "Fixed it.")
        a.markSeen()
        XCTAssertEqual(a.status, .idle)
    }

    func testPermissionAndBackground() {
        var a = SessionActivity()
        a.apply(ev("UserPromptSubmit"))
        XCTAssertEqual(a.apply(ev("Notification", #"{"message":"Claude needs your permission to use Bash","notification_type":"permission_prompt"}"#)),
                       .needsAttention(message: "Claude needs your permission to use Bash"))
        XCTAssertEqual(a.status, .attention)
        a.apply(ev("PreToolUse", #"{"tool_name":"Bash","tool_input":{"command":"sleep 100","run_in_background":true}}"#))
        a.apply(ev("SubagentStart"))
        a.apply(ev("Stop"))
        XCTAssertEqual(a.status, .background)
        // Idle prompt notifications do not override a status.
        a.apply(ev("Notification", #"{"notification_type":"idle_prompt","message":"Claude is waiting for your input"}"#))
        XCTAssertEqual(a.status, .idle)
    }

    func testCodexNotifyKeepsHeuristic() {
        var a = SessionActivity()
        let e = HookEvent.parse(line: #"{"agent":"codex","event":"notify","ts":5,"payload":{"type":"agent-turn-complete","thread-id":"t-1","last-assistant-message":"hi"}}"#)!
        XCTAssertEqual(a.apply(e), .turnFinished(message: "hi"))
        XCTAssertEqual(a.agentSessionId, "t-1")
        XCTAssertFalse(a.hooksSeen)
        let now = Date()
        a.applyHeuristic(lastOutput: now, now: now, isShell: false)
        XCTAssertEqual(a.status, .working)
    }

    func testHeuristic() {
        var a = SessionActivity()
        let t0 = Date()
        a.statusSince = t0
        a.applyHeuristic(lastOutput: t0, now: t0.addingTimeInterval(1), isShell: false)
        XCTAssertEqual(a.status, .starting, "banner output while starting is not work")
        a.applyHeuristic(lastOutput: t0, now: t0.addingTimeInterval(5), isShell: false)
        XCTAssertEqual(a.status, .idle)
        a.applyHeuristic(lastOutput: t0.addingTimeInterval(10), now: t0.addingTimeInterval(10.5), isShell: false)
        XCTAssertEqual(a.status, .working)
        let eff = a.applyHeuristic(lastOutput: t0.addingTimeInterval(20), now: t0.addingTimeInterval(23), isShell: false)
        XCTAssertEqual(eff, .turnFinished(message: nil))
        XCTAssertEqual(a.status, .done)
    }

    func testStallMeansInterrupted() {
        var a = SessionActivity()
        let t0 = Date()
        var e = ev("UserPromptSubmit"); e.ts = t0
        a.apply(e)
        XCTAssertFalse(a.applyStall(lastOutput: t0.addingTimeInterval(5), now: t0.addingTimeInterval(10)))
        XCTAssertTrue(a.applyStall(lastOutput: t0.addingTimeInterval(5), now: t0.addingTimeInterval(30)))
        XCTAssertEqual(a.status, .idle)
    }
}

final class LaunchTests: XCTestCase {
    func testQuote() {
        XCTAssertEqual(shellQuote("abc/def.txt"), "abc/def.txt")
        XCTAssertEqual(shellQuote("it's here"), "'it'\\''s here'")
    }

    func testClaudeCommand() {
        let s = LaunchSpec(kind: .claude, prompt: "fix it's bug", newSessionId: "U-1", hookPath: "/x/den-hook", claudeSettingsPath: "/s.json")
        XCTAssertEqual(s.command(), "claude --session-id U-1 --settings /s.json 'fix it'\\''s bug'")
        let r = LaunchSpec(kind: .claude, prompt: "ignored", resumeId: "U-1", resume: true, hookPath: "/h", claudeSettingsPath: "/s.json")
        XCTAssertEqual(r.command(), "claude --resume U-1 --settings /s.json")
    }

    func testOtherAgents() {
        XCTAssertNil(LaunchSpec(kind: .shell, hookPath: "/h").command())
        let c = LaunchSpec(kind: .codex, prompt: "  ", hookPath: "/h").command()!
        XCTAssertTrue(c.hasPrefix("codex -c 'notify=[\"/h\",\"codex\",\"notify\"]'"))
        XCTAssertFalse(c.hasSuffix("'  '"))
        XCTAssertTrue(LaunchSpec(kind: .codex, resume: true, hookPath: "/h").command()!.hasPrefix("codex resume --last"))
        XCTAssertEqual(LaunchSpec(kind: .antigravity, prompt: "go", hookPath: "/h").command(), "agy -i go")
        XCTAssertEqual(LaunchSpec(kind: .antigravity, resume: true, hookPath: "/h").command(), "agy --continue")
    }

    func testClaudeSettingsJSON() throws {
        let json = LaunchSpec.claudeSettingsJSON(hookPath: "/Apps/Den.app/Contents/MacOS/den-hook")
        let obj = try JSONSerialization.jsonObject(with: Data(json.utf8)) as! [String: Any]
        let hooks = obj["hooks"] as! [String: Any]
        XCTAssertEqual(Set(hooks.keys), Set(LaunchSpec.claudeHookEvents))
        let stop = (hooks["Stop"] as! [[String: Any]])[0]["hooks"] as! [[String: Any]]
        XCTAssertEqual(stop[0]["command"] as? String, "/Apps/Den.app/Contents/MacOS/den-hook claude Stop")
    }
}

final class ReferenceTests: XCTestCase {
    func testCandidates() {
        let text = """
        Saved the chart to /Users/me/proj/out/chart.png and updated docs/README.md.
        See "My Notes/plan v2.md" or ~/Desktop/shot\\ 1.jpg, also [spec](./spec.pdf).
        Not this: https://example.com/a.png nor main.swift
        """
        XCTAssertEqual(PathExtractor.candidates(in: text),
                       ["/Users/me/proj/out/chart.png", "docs/README.md", "My Notes/plan v2.md", "~/Desktop/shot 1.jpg", "./spec.pdf"])
    }

    func testResolveAndOrder() {
        let existing: Set<String> = ["/repo/docs/README.md", "/repo/a.png", "/abs/b.pdf"]
        let refs = PathExtractor.references(in: "a.png then /abs/b.pdf then docs/README.md then a.png again",
                                            bases: ["/repo"], exists: { existing.contains($0) })
        XCTAssertEqual(refs, ["/repo/a.png", "/abs/b.pdf", "/repo/docs/README.md"])
    }

    func testReferenceListIsStable() {
        var l = ReferenceList()
        l.add(["/a.png", "/b.md"])
        l.add(["/c.pdf", "/a.png"])
        XCTAssertEqual(l.paths, ["/a.png", "/b.md", "/c.pdf"])
        l.remove("/b.md")
        l.add(["/b.md"])
        XCTAssertEqual(l.paths, ["/a.png", "/c.pdf"], "removed items stay removed")
    }
}

final class PetTests: XCTestCase {
    func testClassify() {
        XCTAssertEqual(PetAnimation.classify(fileName: "idle.png")?.0, .idle)
        XCTAssertEqual(PetAnimation.classify(fileName: "idle2.png")?.1, 2)
        XCTAssertEqual(PetAnimation.classify(fileName: "Working_3.PNG")?.0, .working)
        XCTAssertEqual(PetAnimation.classify(fileName: "sleeping-1.gif")?.0, .sleep)
        XCTAssertEqual(PetAnimation.classify(fileName: "walk1.png")?.0, .walk)
        XCTAssertEqual(PetAnimation.classify(fileName: "grab2.png")?.0, .grab)
        XCTAssertEqual(PetAnimation.classify(fileName: "held_1.png")?.0, .grab)
        XCTAssertEqual(PetAnimation.resolve(.grab, in: [.idle, .attention]), .attention)
        XCTAssertNil(PetAnimation.classify(fileName: "readme.txt"))
        XCTAssertNil(PetAnimation.classify(fileName: "cat.png"))
    }

    func testLayout() {
        let l = PetAnimation.layout(fileNames: ["working2.png", "working.png", "idle.png", "idle2.png", "notes.txt"])
        XCTAssertEqual(l[.idle], ["idle.png", "idle2.png"])
        XCTAssertEqual(l[.working], ["working.png", "working2.png"])
        let unknown = PetAnimation.layout(fileNames: ["b.png", "a.png"])
        XCTAssertEqual(unknown[.idle], ["a.png", "b.png"])
        XCTAssertEqual(PetAnimation.resolve(.background, in: [.idle, .working]), .working)
        XCTAssertEqual(PetAnimation.resolve(.sleep, in: [.idle]), .idle)
    }

    func testMood() {
        let now = Date()
        let a = UUID(), b = UUID()
        var m = PetBrain.mood(for: [.init(id: a, name: "den", status: .working, statusSince: now),
                                    .init(id: b, name: "kite", status: .attention, statusSince: now)],
                              now: now, lastUserActivity: now)
        XCTAssertEqual(m.animation, .attention)
        XCTAssertEqual(m.focus, b)
        XCTAssertEqual(m.headline, "kite needs you")
        m = PetBrain.mood(for: [.init(id: a, name: "den", status: .idle, statusSince: now.addingTimeInterval(-3600))],
                          now: now, lastUserActivity: now.addingTimeInterval(-3600))
        XCTAssertEqual(m.animation, .sleep)
        m = PetBrain.mood(for: [.init(id: a, name: "den", status: .idle, statusSince: now)], now: now, lastUserActivity: now)
        XCTAssertEqual(m.animation, .sleep, "idle means asleep, right away")
        m = PetBrain.mood(for: [], now: now, lastUserActivity: now)
        XCTAssertEqual(m.animation, .sleep)
        m = PetBrain.mood(for: [.init(id: a, name: "den", status: .done, statusSince: now)], now: now, lastUserActivity: now)
        XCTAssertEqual(m.animation, .done)
        XCTAssertEqual(m.focus, a)
    }
}

// den-hook <agent> <event> [json]
// Called by Claude/Codex hooks (payload on stdin) or Codex `notify` (payload as the last argument).
// Appends {"agent","event","ts","payload"} as ONE line to $DEN_EVENTS_DIR/$DEN_SESSION_ID.jsonl,
// then pings Den through a Darwin notification. Prints nothing and always exits 0 so it never
// changes the agent's behaviour.
import Foundation

let env = ProcessInfo.processInfo.environment
let args = CommandLine.arguments
guard args.count >= 3, let dir = env["DEN_EVENTS_DIR"], let sid = env["DEN_SESSION_ID"] else { exit(0) }
let agent = args[1], event = args[2]

var payloadData: Data
if args.count >= 4 {
    payloadData = Data(args[3].utf8)
} else if isatty(STDIN_FILENO) == 0 {
    payloadData = FileHandle.standardInput.readDataToEndOfFile()
} else {
    payloadData = Data()
}
let payload = (try? JSONSerialization.jsonObject(with: payloadData)) ?? [String: Any]()
let line: [String: Any] = ["agent": agent, "event": event, "ts": Date().timeIntervalSince1970, "payload": payload]
guard var data = try? JSONSerialization.data(withJSONObject: line) else { exit(0) }
data.append(0x0A)

let path = (dir as NSString).appendingPathComponent("\(sid).jsonl")
let fd = open(path, O_WRONLY | O_APPEND | O_CREAT, 0o600)
if fd >= 0 {
    flock(fd, LOCK_EX)
    _ = data.withUnsafeBytes { write(fd, $0.baseAddress, data.count) }
    flock(fd, LOCK_UN)
    close(fd)
}
CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(),
                                     CFNotificationName("dev.den.hook-event" as CFString), nil, nil, true)
exit(0)

import Foundation
import RemoteCore

// Claude Code PreToolUse hook: asks the paired phone (through the Tether helper) before risky tools run.
let input = FileHandle.standardInput.readDataToEndOfFile()
let env = ProcessInfo.processInfo.environment
let out = HookClient.decide(event: input, folder: env["TETHER_FOLDER"], socketPath: env["TETHER_SOCKET"], requestId: env["TETHER_REQUEST"], timeout: HookClient.defaultTimeout)
FileHandle.standardOutput.write(out)

import Foundation
import Testing
@testable import HelperCore

private func shell(_ script: String, _ registry: ProcessRegistry) throws -> ProcessRunner {
    let r = ProcessRunner(executable: URL(fileURLWithPath: "/bin/sh"), arguments: ["-c", script], environment: [:], currentDirectory: nil, registry: registry)
    try r.start(stdin: nil)
    return r
}

private func firstLine(_ r: ProcessRunner) async -> pid_t {
    for await line in r.lines { return pid_t(line) ?? 0 }
    return 0
}

@Test func quittingWithNothingRunningIsInstant() async {
    let began = Date()
    await ProcessRegistry().stopAll(grace: 3)
    #expect(Date().timeIntervalSince(began) < 0.5)
}

@Test(.timeLimit(.minutes(1))) func quittingKillsAProgramThatIgnoresBeingAskedToStop() async throws {
    let registry = ProcessRegistry()
    let r = try shell("trap '' TERM; echo $$; while :; do sleep 0.1; done", registry)
    let pid = await firstLine(r)
    r.terminate()                                   // cancelled just before quitting
    await registry.stopAll(grace: 0.5)
    try await Task.sleep(for: .milliseconds(300))
    #expect(killpg(pid, 0) != 0)
}

@Test(.timeLimit(.minutes(1))) func quittingAlsoKillsWhatACancelledProgramLeftBehind() async throws {
    let registry = ProcessRegistry()
    // The program exits when asked, but its helper (no stdout, ignores TERM) stays.
    let r = try shell("(trap '' TERM; while :; do sleep 0.1; done) >/dev/null 2>&1 & trap 'exit 0' TERM; sleep 0.3; echo $$; while :; do sleep 0.1; done", registry)
    let pid = await firstLine(r)
    r.terminate()
    _ = await r.exitCode
    #expect(killpg(pid, 0) == 0)                    // the leftover is really there
    await registry.stopAll(grace: 0.5)
    try await Task.sleep(for: .milliseconds(300))
    #expect(killpg(pid, 0) != 0)
}

@Test(.timeLimit(.minutes(1))) func finishedProgramsAreForgotten() async throws {
    let registry = ProcessRegistry()
    let r = try shell("true", registry)
    _ = await r.exitCode
    #expect(registry.groups.isEmpty)
}

@Test(.timeLimit(.minutes(1))) func stoppingLetsAProgramCleanUpAndExitByItself() async throws {
    let r = try shell("trap 'exit 7' TERM; echo $$; while :; do sleep 0.1; done", ProcessRegistry())
    _ = await firstLine(r)
    let began = Date()
    r.terminate()
    #expect(await r.exitCode == 7)                  // its own exit, not a kill
    #expect(Date().timeIntervalSince(began) < 2)
}

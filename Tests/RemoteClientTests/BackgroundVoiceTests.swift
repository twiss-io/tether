import Testing
import RemoteClient

@Test func backgroundVoiceRequiresWakePhraseOnEveryTurn() {
    #expect(BackgroundVoice.command("Hey Tether, open Notes") == "open Notes")
    #expect(BackgroundVoice.command("open Notes") == nil)
    #expect(BackgroundVoice.command("Hey Tether") == nil)
    #expect(BackgroundVoice.command("Hey Tethering open Notes") == nil)
    #expect(BackgroundVoice.command("Hey Tether, yes") == nil)
    #expect(BackgroundVoice.command("stop listening.") == "stop listening")
}

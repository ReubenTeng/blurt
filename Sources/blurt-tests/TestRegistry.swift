// Each workstream appends ONE line here: `+ <module>Tests()` — keep it on its own line to avoid merge conflicts.
func allTests() -> [TestCase] {
    []
    + coreTests()
    + audioTests()
    + asrTests()
    + cleanupTests()
    + systemTests()
    // + meetingTests()
    // + summaryTests()
}

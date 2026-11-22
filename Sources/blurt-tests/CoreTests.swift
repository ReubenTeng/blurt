import BlurtCore

func coreTests() -> [TestCase] {
    [
        TestCase(name: "core.audioDuration") {
            try expectEqual(AudioBuffer(samples: Array(repeating: 0, count: 16_000)).duration, 1)
        },
    ]
}

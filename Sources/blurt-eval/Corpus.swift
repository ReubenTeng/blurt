import Foundation

let subsets = ["libri-clean", "libri-other", "dictation"]

struct Utterance: Codable {
    let id: String
    let audio: String
    let reference: String
    let intended: String
    let source: String
    var voice: String? = nil
}

func run(_ executable: String, _ arguments: [String]) throws {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: executable)
    process.arguments = arguments
    try process.run()
    process.waitUntilExit()
    guard process.terminationStatus == 0 else {
        throw EvalError("\(executable) exited with status \(process.terminationStatus)")
    }
}

func fetch(_ root: URL) throws -> [Utterance] {
    let fs = FileManager.default
    try fs.createDirectory(at: root, withIntermediateDirectories: true)
    var manifest: [Utterance] = []
    for (split, count, checksum) in [
        ("clean", 200, "32fa31d27d2e1cad72775fee3f4849a9"),
        ("other", 100, "fb5a50374b501bb3bac4815ee91d3135")
    ] {
        let name = "test-\(split)"
        let archive = root.appendingPathComponent("\(name).tar.gz")
        if !fs.fileExists(atPath: archive.path) {
            let download = archive.appendingPathExtension("partial")
            try run("/usr/bin/curl", ["-fsSL", "--retry", "2", "-o", download.path,
                                     "https://www.openslr.org/resources/12/\(name).tar.gz"])
            try run("/sbin/md5", ["-q", "-c", checksum, download.path])
            try fs.moveItem(at: download, to: archive)
        } else {
            try run("/sbin/md5", ["-q", "-c", checksum, archive.path])
        }
        try run("/usr/bin/tar", ["-xf", archive.path, "-C", root.path, "LibriSpeech/\(name)"])
        let path = root.appendingPathComponent("LibriSpeech/\(name)")
        guard let contents = fs.enumerator(at: path, includingPropertiesForKeys: nil) else {
            throw EvalError("Cannot read \(path.path)")
        }
        var entries: [Utterance] = []
        for case let file as URL in contents where file.lastPathComponent.hasSuffix(".trans.txt") {
            let lines = try String(contentsOf: file, encoding: .utf8).split(whereSeparator: \.isNewline)
            for line in lines {
                let fields = line.split(separator: " ", maxSplits: 1)
                guard fields.count == 2 else { throw EvalError("Invalid transcript in \(file.path)") }
                let id = String(fields[0])
                let parts = id.split(separator: "-")
                guard parts.count == 3 else { throw EvalError("Invalid LibriSpeech ID \(id)") }
                let reference = String(fields[1])
                entries.append(Utterance(id: id, audio: "LibriSpeech/\(name)/\(parts[0])/\(parts[1])/\(id).flac",
                                         reference: reference, intended: reference, source: "libri-\(split)"))
            }
        }
        let sorted = entries.sorted { $0.id < $1.id }
        guard sorted.count >= count else { throw EvalError("Too few transcripts in \(name)") }
        manifest += (0..<count).map { sorted[$0 * sorted.count / count] }
    }

    let voices = ["Samantha", "Daniel", "Karen", "Moira", "Tessa"]
    let speechDir = root.appendingPathComponent("dictation")
    try fs.createDirectory(at: speechDir, withIntermediateDirectories: true)
    for (index, pair) in dictation.enumerated() {
        let voice = voices[index % voices.count]
        let id = String(format: "dictation-%03d", index + 1)
        let audio = "dictation/\(id).aiff"
        let output = root.appendingPathComponent(audio)
        let staging = speechDir.appendingPathComponent("partial.aiff")
        try run("/usr/bin/say", ["-v", voice, "-r", "175", "-o", staging.path, pair.0])
        if fs.fileExists(atPath: output.path) {
            _ = try fs.replaceItemAt(output, withItemAt: staging)
        } else {
            try fs.moveItem(at: staging, to: output)
        }
        manifest.append(Utterance(id: id, audio: audio, reference: pair.0, intended: pair.1,
                                  source: "dictation", voice: voice))
    }
    try encode(manifest).write(to: root.appendingPathComponent("manifest.json"), options: .atomic)
    return manifest
}

private let dictation = [
    ("Um, can you send me the notes from Tuesday, no wait, Wednesday?", "Can you send me the notes from Wednesday?"),
    ("Hey Sam, uh, I am running five minutes late.", "Hey Sam, I am running five minutes late."),
    ("Let's book the small room, actually the big room, for the workshop.", "Let's book the big room for the workshop."),
    ("Uh, please move the invoice to the shared folder.", "Please move the invoice to the shared folder."),
    ("Can we ship on Friday, no, make that Thursday?", "Can we ship on Thursday?"),
    ("I think we need three copies, sorry, four copies for the front desk.", "I think we need four copies for the front desk."),
    ("Um, thanks for making time today. I will send the draft tomorrow.", "Thanks for making time today. I will send the draft tomorrow."),
    ("Please pick up milk and, uh, eggs on the way home.", "Please pick up milk and eggs on the way home."),
    ("Add Priya to the invite, actually add Maya too.", "Add Priya and Maya to the invite."),
    ("The package should go to Boston, sorry, Austin.", "The package should go to Austin."),
    ("Uh, did you get a chance to test the new build?", "Did you get a chance to test the new build?"),
    ("Set aside twenty minutes, no, thirty minutes for questions.", "Set aside thirty minutes for questions."),
    ("Um, my train gets in at noon. Can you meet me outside?", "My train gets in at noon. Can you meet me outside?"),
    ("I will take the blue one, actually the green one if it is still in stock.", "I will take the green one if it is still in stock."),
    ("Could you, uh, check whether the receipt came through?", "Could you check whether the receipt came through?"),
    ("Put the photos in the March folder, no, the April folder.", "Put the photos in the April folder."),
    ("Um, just checking whether we are still on for dinner.", "Just checking whether we are still on for dinner."),
    ("Please set the status to blocked, actually set it to in review.", "Please set the status to in review."),
    ("Hi, uh, I left my keys on the kitchen counter.", "Hi, I left my keys on the kitchen counter."),
    ("Call the vendor after lunch, no wait, before lunch.", "Call the vendor before lunch."),
    ("Hey, um, could you cover the first half of my shift?", "Hey, could you cover the first half of my shift?"),
    ("Send the slides to the design team, sorry, the research team.", "Send the slides to the research team."),
    ("Please bring a charger, uh, mine stopped working this morning.", "Please bring a charger. Mine stopped working this morning."),
    ("The total is sixty dollars, sorry, sixteen dollars.", "The total is sixteen dollars."),
    ("Um, I can join the call but I will be on mute.", "I can join the call but I will be on mute."),
    ("Let's take the bus, actually let's walk if it stops raining.", "Let's walk if it stops raining."),
    ("Uh, the link in the old calendar invite is expired.", "The link in the old calendar invite is expired."),
    ("I ordered two boxes, no, three boxes of labels.", "I ordered three boxes of labels."),
    ("All good here, um, thanks for checking in.", "All good here. Thanks for checking in."),
    ("Could we meet downstairs, actually just meet me by the elevators?", "Could you meet me by the elevators?"),
    ("Uh, please keep the old file until the backup finishes.", "Please keep the old file until the backup finishes."),
    ("The clinic is on Oak Street, sorry, Elm Street.", "The clinic is on Elm Street."),
    ("Can you, um, send a photo of the front door?", "Can you send a photo of the front door?"),
    ("Make the reservation for six, no wait, seven people.", "Make the reservation for seven people."),
    ("Uh, I have a question about the last section of your memo.", "I have a question about the last section of your memo."),
    ("Please share the draft on Monday, actually Tuesday morning.", "Please share the draft on Tuesday morning."),
    ("Hi team, um, the demo recording is ready to review.", "Hi team, the demo recording is ready to review."),
    ("Put the chairs by the back wall, no, next to the window.", "Put the chairs next to the window."),
    ("I might, uh, need to leave the meeting a few minutes early.", "I might need to leave the meeting a few minutes early."),
    ("Let's order pizza, actually order sandwiches for everyone.", "Let's order sandwiches for everyone."),
    ("Um, please turn off the hallway light when you go out.", "Please turn off the hallway light when you go out."),
    ("The new password expires in ten days, sorry, twelve days.", "The new password expires in twelve days."),
    ("Can you put the review comments, uh, in the document itself?", "Can you put the review comments in the document itself?"),
    ("Save a copy in downloads, no, save it on the desktop.", "Save a copy on the desktop."),
    ("Uh, thanks for the heads up. I can take it from here.", "Thanks for the heads up. I can take it from here."),
    ("The talk starts at nine, actually at nine thirty.", "The talk starts at nine thirty."),
    ("Um, remind me to bring the spare badge tomorrow.", "Remind me to bring the spare badge tomorrow."),
    ("Email me the final quote, no wait, send it to the whole team.", "Email the final quote to the whole team."),
    ("Could you, uh, show me how you made that chart?", "Could you show me how you made that chart?"),
    ("The package weighs eight pounds, sorry, eighteen pounds.", "The package weighs eighteen pounds.")
]

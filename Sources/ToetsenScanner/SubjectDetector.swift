import Foundation
import CoreGraphics
import Vision

/// Recognises the school subject from the page header (Dutch, French, English, German keywords).
enum SubjectDetector {
    static let unsorted = "Niet gesorteerd"

    static let catalog: [(subject: String, keywords: [String])] = [
        ("Wiskunde", ["wiskunde", "mathematics", "maths", "math", "mathematiques", "mathematique", "mathematik",
                         "algebra", "meetkunde", "geometrie", "geometry", "rekenen", "goniometrie"]),
        ("Chemie", ["chemie", "chemistry", "chimie", "scheikunde"]),
        ("Fysica", ["fysica", "physics", "physique", "natuurkunde", "physik"]),
        ("Biologie", ["biologie", "biology"]),
        ("Wetenschappen", ["natuurwetenschappen", "wetenschappen", "science", "sciences", "wetenschap en techniek",
                     "natuurwetenschap", "sciences naturelles"]),
        ("Nederlands", ["nederlands", "dutch", "neerlandais", "niederlandisch"]),
        ("Frans", ["frans", "french", "francais", "franzosisch"]),
        ("Engels", ["engels", "english", "anglais", "englisch"]),
        ("Duits", ["duits", "german", "allemand", "deutsch"]),
        ("Spaans", ["spaans", "spanish", "espagnol", "espanol"]),
        ("Latijn", ["latijn", "latin", "latein"]),
        ("Grieks", ["grieks", "greek", "grec"]),
        ("Geschiedenis", ["geschiedenis", "history", "histoire", "geschichte"]),
        ("Aardrijkskunde", ["aardrijkskunde", "geography", "geographie", "geografie", "erdkunde"]),
        ("Levensbeschouwing", ["godsdienst", "religie", "zedenleer", "levensbeschouwing", "religion", "morale", "ethiek"]),
        ("Economie", ["economie", "economics", "economy", "bedrijfseconomie", "wirtschaft"]),
        ("Informatica", ["informatica", "computer science", "ict", "informatique", "programmeren"]),
        ("Techniek", ["techniek", "technologie", "technology"]),
        ("Muziek", ["muziek", "music", "musique", "muzikale opvoeding"]),
        ("Beeld", ["plastische opvoeding", "beeldende vorming", "arts plastiques", "tekenen"]),
        ("Mens en maatschappij", ["wereldorientatie", "mens en maatschappij", "maatschappelijke vorming", "burgerschap",
                            "sociale wetenschappen", "social studies"]),
        ("Lichamelijke opvoeding", ["lichamelijke opvoeding", "physical education", "turnen", "sport"]),
    ]

    static var allSubjects: [String] { catalog.map(\.subject) }

    static func fold(_ s: String) -> String {
        let lowered = s.folding(options: [.diacriticInsensitive, .caseInsensitive, .widthInsensitive], locale: nil).lowercased()
        let mapped = lowered.unicodeScalars.map { CharacterSet.alphanumerics.contains($0) ? Character($0) : " " }
        let words = String(mapped).split(separator: " ")
        return " " + words.joined(separator: " ") + " "
    }

    /// Scores subjects in free text. Returns the best subject or nil.
    static func detect(inText text: String) -> String? {
        best(scores(fold(text)))
    }

    private static func scores(_ folded: String) -> [String: Int] {
        var result: [String: Int] = [:]
        for entry in catalog {
            for kw in entry.keywords where folded.contains(" \(kw) ") {
                result[entry.subject, default: 0] += 1
            }
        }
        return result
    }

    private static func best(_ scores: [String: Int]) -> String? {
        scores.max { a, b in a.value == b.value ? a.key > b.key : a.value < b.value }?.key
    }

    /// Looks at the top of the page first (where the header with the subject usually is),
    /// then at the whole page.
    static func detect(image: CGImage) -> String? {
        if let top = ImageUtil.crop(image, topFraction: 0.3),
           let s = best(scores(fold(recognize(top).joined(separator: " \n ")))) {
            return s
        }
        let all = recognize(image)
        // On the full page, require the subject to be fairly prominent (avoid matching words in questions).
        let sc = scores(fold(all.prefix(12).joined(separator: " \n ")))
        return best(sc)
    }

    static func recognize(_ image: CGImage) -> [String] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = false
        let wanted = ["nl-NL", "fr-FR", "en-US", "de-DE"]
        if let supported = try? request.supportedRecognitionLanguages() {
            let langs = wanted.filter { supported.contains($0) }
            if !langs.isEmpty { request.recognitionLanguages = langs }
        }
        let handler = VNImageRequestHandler(cgImage: image, options: [:])
        do { try handler.perform([request]) } catch { return [] }
        return (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }
    }
}

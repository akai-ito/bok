import SwiftUI

struct SpokenPreferences: DynamicProperty {
  @AppStorage("speechModel") var engine = "Voxtral"
  @AppStorage("voxtralSpeaker") var preset = "casual_female"
  @AppStorage("matchSpeechLanguage") var match = true
  @AppStorage("studioSpeaker") var speaker = "sohee"
  @AppStorage("studioTone") var tone = "warm"

  var voxtral: Bool { engine == "Voxtral" }
  var voice: String { voxtral ? preset : speaker }

  struct Request: Encodable, Equatable {
    let voice: String
    let tone: String?
    let matchLanguage: Bool?
    let language: String
    let text: String

    enum CodingKeys: String, CodingKey {
      case voice, tone, language, text
      case matchLanguage = "match_language"
    }
  }

  func request(_ text: String, language: String) -> Request {
    Request(
      voice: voice, tone: voxtral ? nil : tone, matchLanguage: voxtral ? match : nil,
      language: language, text: text)
  }

  func label(_ language: String) -> String {
    if !voxtral { return "\(speaker.capitalized) · \(tone.capitalized)" }
    if match && language != "English" {
      return language + (language == "Arabic" || preset.hasSuffix("_male") ? " Male" : " Female")
    }
    return preset.replacingOccurrences(of: "_", with: " ").capitalized
  }
}

struct VoicePickers: View {
  var allowQwen = true
  var prefs = SpokenPreferences()
  var body: some View {
    if allowQwen {
      Picker("Speech model", selection: prefs.$engine) {
        Text("Voxtral").tag("Voxtral")
        Text("Qwen").tag("Qwen")
      }
    }
    if prefs.voxtral {
      Picker("Voice", selection: prefs.$preset) {
        ForEach(
          ["casual_female", "cheerful_female", "neutral_female", "casual_male", "neutral_male"],
          id: \.self
        ) { name in
          Text(name.replacingOccurrences(of: "_", with: " ").capitalized).tag(name)
        }
      }
      Toggle("Match language", isOn: prefs.$match)
    } else {
      Picker("Voice", selection: prefs.$speaker) {
        ForEach(VoiceStyle.voices, id: \.self) { name in Text(name.capitalized).tag(name) }
      }
      Picker("Tone", selection: prefs.$tone) {
        ForEach(VoiceStyle.tones, id: \.self) { name in Text(name.capitalized).tag(name) }
      }
    }
  }
}

struct VoiceChoice: View {
  var language = "English"
  var prefs = SpokenPreferences()

  var body: some View {
    Menu {
      VoicePickers(allowQwen: ["English", "French", "Spanish"].contains(language))
    } label: {
      HStack(spacing: Measure.tight) {
        Text(prefs.label(language))
        Image(systemName: "chevron.down").font(.caption)
      }.font(TypeStyle.detail).frame(minHeight: Measure.hit)
    }.accessibilityHint("Choose the speech model and voice.")
  }
}

struct VoiceSettings: View {
  @AppStorage("refineDictation") private var refine = false
  var prefs = SpokenPreferences()
  @State private var sample = "English"

  private static let examples = [
    ("English", "Let’s take a moment. You have time to find the words, and I’m listening."),
    ("French", "Le mot juste. Elle cherchait le mot juste pour exprimer cette idée."),
    ("Spanish", "Perdona, ¿a qué hora empieza la película?"),
    ("German", "Entschuldigung, wann beginnt der Film?"),
    ("Italian", "A che ora inizia il film?"),
    ("Portuguese", "A que horas começa o filme?"),
    ("Dutch", "Hoe laat begint de film?"),
    ("Hindi", "फ़िल्म कितने बजे शुरू होगी?"),
    ("Arabic", "في أي ساعة يبدأ الفيلم؟"),
  ]

  var body: some View {
    Form {
      Section {
        Label("Live Codex Voice", systemImage: "phone")
      } header: {
        Text("Calls")
      } footer: {
        Text("Tap the phone in a Codex chat to call Bok. Audio goes to OpenAI. You can type or move around Bok while talking. End stops the microphone and keeps the conversation.")
      }
      Section {
        VoicePickers()
      } header: {
        Text("Read aloud")
      } footer: {
        if prefs.voxtral {
          Text(
            prefs.match
              ? "Voxtral uses your chosen voice for English and a matching preset for other languages. Arabic has a male preset only."
              : "Voxtral keeps your chosen voice across languages. Pronunciation may vary.")
        } else {
          Text("Qwen uses the selected voice and tone for reading aloud.")
        }
      }
      Section {
        Picker("Preview language", selection: $sample) {
          ForEach(Self.examples.prefix(prefs.voxtral ? Self.examples.count : 3), id: \.0) {
            name, _ in
            Text(name).tag(name)
          }
        }
        if let phrase = Self.examples.first(where: { $0.0 == sample }) {
          HearPhrase(label: "Preview voice", text: phrase.1, language: sample)
        }
      } footer: {
        Text(
          "Read aloud and Mot juste use this Studio voice.")
      }
      Section {
        Toggle("Review with Mot juste", isOn: $refine)
      } header: {
        Text("Dictation")
      } footer: {
        Text(
          "Review stops recording and asks Studio to refine your words. Resolve any important questions, then send or copy the result. With review off, Finish sends directly. Edit is always available."
        )
      }
      Section {
        Text(
          "Tap the microphone to dictate. Audio goes to your private Studio for transcription. Mute pauses the microphone. A pause in speech never sends a question."
        ).font(.subheadline).foregroundStyle(Ink.passage)
      }
    }.onChange(of: prefs.engine) {
      if !prefs.voxtral && !Self.examples.prefix(3).contains(where: { $0.0 == sample }) {
        sample = "English"
      }
    }.navigationTitle("Voice & dictation").navigationBarTitleDisplayMode(.inline).tint(
      VoiceStyle.mint)
  }
}

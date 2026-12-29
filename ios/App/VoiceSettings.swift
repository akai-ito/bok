import SwiftUI

struct VoicePickers: View {
  @AppStorage("studioSpeaker") private var voice = "sohee"
  @AppStorage("studioTone") private var tone = "warm"

  var body: some View {
    Picker("Voice", selection: $voice) {
      ForEach(VoiceStyle.voices, id: \.self) { name in Text(name.capitalized).tag(name) }
    }
    Picker("Tone", selection: $tone) {
      ForEach(VoiceStyle.tones, id: \.self) { name in Text(name.capitalized).tag(name) }
    }
  }
}

struct VoiceChoice: View {
  @AppStorage("studioSpeaker") private var voice = "sohee"
  @AppStorage("studioTone") private var tone = "warm"

  var body: some View {
    Menu {
      VoicePickers()
    } label: {
      HStack(spacing: Measure.tight) {
        Text("\(voice.capitalized) · \(tone.capitalized)")
        Image(systemName: "chevron.down").font(.caption)
      }.font(TypeStyle.detail).frame(minHeight: Measure.hit)
    }.accessibilityHint("Choose a voice and tone.")
  }
}

struct VoiceSettings: View {
  @AppStorage("refineDictation") private var refine = false

  var body: some View {
    Form {
      Section {
        VoicePickers()
        HearPhrase(
          label: "Preview voice",
          text: "Let’s take a moment. You have time to find the words, and I’m listening.")
      } header: {
        Text("Spoken replies")
      } footer: {
        Text(
          "Chat, Read aloud and Mot juste share this voice. Tap its name during playback to change it."
        )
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
          "Audio goes to your private Studio for transcription. Mute pauses the microphone. A pause in speech never sends a question."
        ).font(.subheadline).foregroundStyle(Ink.passage)
      }
    }.navigationTitle("Voice & dictation").navigationBarTitleDisplayMode(.inline).tint(
      VoiceStyle.mint)
  }
}

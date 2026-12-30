import AVFoundation
import Combine
import Foundation

@MainActor
final class MeetingRecordingPlayer: NSObject, ObservableObject, AVAudioPlayerDelegate {
  @Published private(set) var isPlaying = false
  @Published private(set) var errorMessage: String?
  private var players: [AVAudioPlayer] = []

  func play(_ chunk: MeetingAudioChunk) {
    stop()
    errorMessage = nil
    do {
      players = try chunk.tracks.map { try AVAudioPlayer(contentsOf: $0.url) }
      let origin = chunk.tracks.map(\.startedAt).min() ?? chunk.startedAt
      let start = (players.first?.deviceCurrentTime ?? 0) + 0.1
      for (player, track) in zip(players, chunk.tracks) {
        player.delegate = self
        guard player.prepareToPlay(),
          player.play(atTime: start + track.startedAt.timeIntervalSince(origin))
        else { throw CocoaError(.fileReadCorruptFile) }
      }
      isPlaying = !players.isEmpty
    } catch {
      stop()
      errorMessage = error.localizedDescription
    }
  }

  func stop() {
    for player in players { player.stop() }
    players.removeAll()
    isPlaying = false
  }

  nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
    Task { @MainActor in
      self.players.removeAll { $0 === player }
      self.isPlaying = !self.players.isEmpty
      if !flag {
        self.stop()
        self.errorMessage = String(localized: "The recording could not be played.")
      }
    }
  }
}

import Foundation

/// A timeline card a workflow candidate is based on. `ref` is the short ID the model
/// must cite, so every suggestion can be traced back to real cards.
struct WorkflowEvidence: Equatable, Sendable, Identifiable {
  let ref: String
  let day: String
  let startTimestamp: String
  let title: String
  let summary: String
  let app: String?

  var id: String { ref }
}

struct WorkflowCandidate: Equatable, Sendable, Identifiable {
  enum Kind: String, Sendable {
    case repeatedActivity = "repeated_activity"
    case appSequence = "app_sequence"
  }

  let id: String
  let kind: Kind
  let label: String
  let occurrenceCount: Int
  let dayCount: Int
  let evidence: [WorkflowEvidence]
}

/// Finds repeated work in timeline cards without any model call: similar card titles that
/// recur across days, and app hand-offs (A then B) that happen again and again.
enum WorkflowInsightsDetector {
  static let minimumOccurrences = 3
  static let minimumDays = 2
  static let maximumCandidates = 6
  static let maximumEvidencePerCandidate = 6
  static let titleSimilarityThreshold = 0.6

  static func detect(cards: [TimelineCard]) -> [WorkflowCandidate] {
    let workCards = cards.enumerated()
      .filter { isWorkCard($0.element) }
      .sorted { lhs, rhs in
        if lhs.element.day != rhs.element.day { return lhs.element.day < rhs.element.day }
        if let l = lhs.element.startTs, let r = rhs.element.startTs, l != r { return l < r }
        return lhs.offset < rhs.offset
      }
      .map(\.element)

    var refs: [UUID: String] = [:]
    for (index, card) in workCards.enumerated() {
      refs[card.id] = "C\(index + 1)"
    }

    let candidates =
      repeatedActivities(in: workCards, refs: refs) + appSequences(in: workCards, refs: refs)

    return Array(
      candidates.sorted {
        if $0.dayCount != $1.dayCount { return $0.dayCount > $1.dayCount }
        if $0.occurrenceCount != $1.occurrenceCount {
          return $0.occurrenceCount > $1.occurrenceCount
        }
        return $0.id < $1.id
      }
      .prefix(maximumCandidates)
    )
  }

  // MARK: - Repeated activities

  private static func repeatedActivities(
    in cards: [TimelineCard], refs: [UUID: String]
  ) -> [WorkflowCandidate] {
    var clusters: [(tokens: Set<String>, cards: [TimelineCard])] = []
    for card in cards {
      let tokens = titleTokens(card.title)
      guard tokens.count >= 2 else { continue }
      if let index = clusters.firstIndex(where: {
        jaccard($0.tokens, tokens) >= titleSimilarityThreshold
      }) {
        clusters[index].cards.append(card)
      } else {
        clusters.append((tokens, [card]))
      }
    }

    return clusters.compactMap { cluster in
      let days = Set(cluster.cards.map(\.day))
      guard cluster.cards.count >= minimumOccurrences, days.count >= minimumDays else {
        return nil
      }
      let label = cluster.cards[0].title.trimmingCharacters(in: .whitespacesAndNewlines)
      return WorkflowCandidate(
        id: "activity:\(cluster.tokens.sorted().joined(separator: "-"))",
        kind: .repeatedActivity,
        label: label,
        occurrenceCount: cluster.cards.count,
        dayCount: days.count,
        evidence: evidence(spreadAcrossDays: cluster.cards, refs: refs)
      )
    }
  }

  static func titleTokens(_ title: String) -> Set<String> {
    let words = title.lowercased()
      .components(separatedBy: CharacterSet.letters.inverted)
      .filter { $0.count >= 3 && !stopWords.contains($0) }
    return Set(words)
  }

  private static func jaccard(_ lhs: Set<String>, _ rhs: Set<String>) -> Double {
    let union = lhs.union(rhs).count
    guard union > 0 else { return 0 }
    return Double(lhs.intersection(rhs).count) / Double(union)
  }

  private static let stopWords: Set<String> = [
    "the", "and", "for", "with", "from", "into", "onto", "about", "while", "then",
    "this", "that", "some", "more", "via", "using", "working", "work",
  ]

  // MARK: - App sequences

  private static func appSequences(
    in cards: [TimelineCard], refs: [UUID: String]
  ) -> [WorkflowCandidate] {
    var pairs: [String: (from: String, to: String, cards: [TimelineCard], count: Int)] = [:]
    let cardsByDay = Dictionary(grouping: cards, by: \.day)

    for dayCards in cardsByDay.values {
      for (previous, next) in zip(dayCards, dayCards.dropFirst()) {
        guard let from = primaryApp(previous), let to = primaryApp(next),
          from.caseInsensitiveCompare(to) != .orderedSame
        else { continue }
        let key = "\(from.lowercased())→\(to.lowercased())"
        var entry = pairs[key] ?? (from, to, [], 0)
        entry.count += 1
        let existingIDs = Set(entry.cards.map(\.id))
        entry.cards += [previous, next].filter { !existingIDs.contains($0.id) }
        pairs[key] = entry
      }
    }

    return pairs.compactMap { key, entry in
      let days = Set(entry.cards.map(\.day))
      guard entry.count >= minimumOccurrences, days.count >= minimumDays else { return nil }
      return WorkflowCandidate(
        id: "sequence:\(key)",
        kind: .appSequence,
        label: "\(entry.from) → \(entry.to)",
        occurrenceCount: entry.count,
        dayCount: days.count,
        evidence: evidence(spreadAcrossDays: entry.cards, refs: refs)
      )
    }
  }

  private static func primaryApp(_ card: TimelineCard) -> String? {
    guard let raw = card.appSites?.primary?.trimmingCharacters(in: .whitespacesAndNewlines),
      !raw.isEmpty
    else { return nil }
    return raw
  }

  // MARK: - Helpers

  private static func isWorkCard(_ card: TimelineCard) -> Bool {
    let category = card.category.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    return category != "system" && category != "idle"
  }

  /// Takes cards round-robin across days so the cited evidence shows the repetition.
  private static func evidence(
    spreadAcrossDays cards: [TimelineCard], refs: [UUID: String]
  ) -> [WorkflowEvidence] {
    let days = Array(Set(cards.map(\.day))).sorted()
    var queues = days.map { day in cards.filter { $0.day == day } }
    var picked: [TimelineCard] = []
    while picked.count < maximumEvidencePerCandidate, queues.contains(where: { !$0.isEmpty }) {
      for index in queues.indices where !queues[index].isEmpty {
        guard picked.count < maximumEvidencePerCandidate else { break }
        picked.append(queues[index].removeFirst())
      }
    }

    return picked.sorted { ($0.day, $0.startTs ?? 0) < ($1.day, $1.startTs ?? 0) }
      .compactMap { card in
        guard let ref = refs[card.id] else { return nil }
        return WorkflowEvidence(
          ref: ref,
          day: card.day,
          startTimestamp: card.startTimestamp,
          title: card.title,
          summary: card.summary,
          app: primaryApp(card)
        )
      }
  }
}

import SwiftUI
import WidgetKit

// The Follow-ups widget: who you owe a follow-up today. The app writes a snapshot into the
// App Group on every change (lib/core/platform/home_widgets.dart); the widget counts "due
// today" from the dates itself, so the count moves on at midnight without the app running.
// With App lock or Hide in recent apps on, the snapshot carries no names: counts only.

private let appGroup = "group.com.axialforge.cardkeep"

struct FollowUpSnapshot: Decodable {
  struct Row: Decodable, Identifiable {
    let id: String
    let name: String
    let company: String?
    let event: String?
    let due: Int

    var dueDate: Date { Date(timeIntervalSince1970: TimeInterval(due)) }
  }

  let isPrivate: Bool
  let due: [Int]
  let rows: [Row]

  enum CodingKeys: String, CodingKey {
    case isPrivate = "private"
    case due, rows
  }

  static func load() -> FollowUpSnapshot? {
    guard let json = UserDefaults(suiteName: appGroup)?.string(forKey: "followups"),
      let data = json.data(using: .utf8)
    else { return nil }
    return try? JSONDecoder().decode(FollowUpSnapshot.self, from: data)
  }
}

/// The snapshot as it reads at one moment.
struct FollowUpEntry: TimelineEntry {
  let date: Date
  let snapshot: FollowUpSnapshot?

  private var calendar: Calendar { .current }
  private var today: Date { calendar.startOfDay(for: date) }
  private var tomorrow: Date { calendar.date(byAdding: .day, value: 1, to: today)! }
  private var nextWeek: Date { calendar.date(byAdding: .day, value: 7, to: today)! }
  private var dates: [Date] { (snapshot?.due ?? []).map { Date(timeIntervalSince1970: TimeInterval($0)) } }

  /// Due today or earlier.
  var dueCount: Int { dates.filter { $0 < tomorrow }.count }
  var overdueCount: Int { dates.filter { $0 < today }.count }
  /// Coming up in the rest of the week (not yet due).
  var laterThisWeek: Int { dates.filter { $0 >= tomorrow && $0 < nextWeek }.count }
  var isPrivate: Bool { snapshot?.isPrivate ?? false }
  var rows: [FollowUpSnapshot.Row] { snapshot?.rows ?? [] }

  /// "Today", "Yesterday", "3 days overdue", "Tomorrow", "Thu", "Mar 4".
  func label(for due: Date) -> String {
    let day = calendar.startOfDay(for: due)
    let days = calendar.dateComponents([.day], from: today, to: day).day ?? 0
    switch days {
    case ..<(-1): return "\(-days) days overdue"
    case -1: return "Yesterday"
    case 0: return "Today"
    case 1: return "Tomorrow"
    case 2..<7: return due.formatted(.dateTime.weekday(.abbreviated))
    default: return due.formatted(.dateTime.month(.abbreviated).day())
    }
  }

  func isOverdue(_ row: FollowUpSnapshot.Row) -> Bool { row.dueDate < today }
  func isDue(_ row: FollowUpSnapshot.Row) -> Bool { row.dueDate < tomorrow }

  static let placeholder = FollowUpEntry(
    date: .now,
    snapshot: FollowUpSnapshot(
      isPrivate: false,
      due: [Int(Date.now.addingTimeInterval(-86_400 * 2).timeIntervalSince1970), Int(Date.now.timeIntervalSince1970)],
      rows: [
        .init(id: "1", name: "Dana Whitfield", company: "Northwind Capital", event: nil,
              due: Int(Date.now.addingTimeInterval(-86_400 * 2).timeIntervalSince1970)),
        .init(id: "2", name: "Marcus Lee", company: "Helios Partners", event: nil, due: Int(Date.now.timeIntervalSince1970)),
      ]))
}

struct FollowUpProvider: TimelineProvider {
  func placeholder(in context: Context) -> FollowUpEntry { .placeholder }

  func getSnapshot(in context: Context, completion: @escaping (FollowUpEntry) -> Void) {
    let saved = FollowUpSnapshot.load()
    completion(context.isPreview && saved == nil ? .placeholder : FollowUpEntry(date: .now, snapshot: saved))
  }

  /// One entry now and one each midnight for a week: "due today" only changes at midnight
  /// or when the app writes a new snapshot (which reloads the timeline).
  func getTimeline(in context: Context, completion: @escaping (Timeline<FollowUpEntry>) -> Void) {
    let saved = FollowUpSnapshot.load()
    let calendar = Calendar.current
    let today = calendar.startOfDay(for: .now)
    var entries = [FollowUpEntry(date: .now, snapshot: saved)]
    for day in 1...7 {
      entries.append(FollowUpEntry(date: calendar.date(byAdding: .day, value: day, to: today)!, snapshot: saved))
    }
    completion(Timeline(entries: entries, policy: .atEnd))
  }
}

// MARK: Views

private struct Header: View {
  var body: some View {
    Text("FOLLOW-UPS").font(.system(size: 10, weight: .bold)).kerning(1.4).foregroundStyle(Brand.orange)
  }
}

/// The count due today, or "All caught up".
private struct DueCount: View {
  let entry: FollowUpEntry
  var big: CGFloat = 44

  var body: some View {
    if entry.snapshot == nil {
      Text("Open CardKeep to show your follow-ups")
        .font(.caption).foregroundStyle(Brand.ivory.opacity(0.7))
    } else if entry.dueCount == 0 {
      VStack(alignment: .leading, spacing: 2) {
        Image(systemName: "checkmark.circle.fill").font(.system(size: big * 0.6)).foregroundStyle(Brand.orange)
        Text("All caught up").font(.system(.headline, design: .serif)).foregroundStyle(Brand.ivory)
        Text(entry.laterThisWeek == 0 ? "Nothing due this week" : "\(entry.laterThisWeek) later this week")
          .font(.caption).foregroundStyle(Brand.ivory.opacity(0.6))
      }
    } else {
      VStack(alignment: .leading, spacing: 0) {
        Text("\(entry.dueCount)")
          .font(.system(size: big, weight: .semibold, design: .serif)).foregroundStyle(Brand.ivory)
          .contentTransition(.numericText())
        Text("due today").font(.caption.weight(.medium)).foregroundStyle(Brand.ivory.opacity(0.7))
        if entry.overdueCount > 0 {
          Text("\(entry.overdueCount) overdue").font(.caption.weight(.semibold)).foregroundStyle(Brand.orange)
        }
      }
    }
  }
}

private struct PersonRow: View {
  let entry: FollowUpEntry
  let row: FollowUpSnapshot.Row

  var body: some View {
    VStack(alignment: .leading, spacing: 1) {
      Text(row.name).font(.subheadline.weight(.semibold)).foregroundStyle(Brand.ivory).lineLimit(1)
      HStack(spacing: 4) {
        if let company = row.company {
          Text(company).lineLimit(1)
          Text("·")
        }
        Text(entry.label(for: row.dueDate))
          .foregroundStyle(entry.isOverdue(row) ? Brand.orange : Brand.ivory.opacity(0.6))
          .layoutPriority(1)
      }
      .font(.caption).foregroundStyle(Brand.ivory.opacity(0.6))
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }
}

private struct NamesHidden: View {
  var body: some View {
    Label("Names hidden for privacy", systemImage: "lock.fill")
      .font(.caption).foregroundStyle(Brand.ivory.opacity(0.6))
  }
}

/// Rows, each opening the contact (medium and large). [split] puts a "Coming up" line
/// between the follow-ups due and the later ones (large).
private struct PeopleList: View {
  let entry: FollowUpEntry
  let limit: Int
  var split = false

  var body: some View {
    let shown = Array(entry.rows.prefix(limit))
    VStack(alignment: .leading, spacing: 8) {
      if entry.isPrivate {
        NamesHidden()
      } else if shown.isEmpty {
        Text(entry.snapshot == nil ? "" : "No follow-ups open")
          .font(.caption).foregroundStyle(Brand.ivory.opacity(0.6))
      } else {
        let firstLater = shown.firstIndex { !entry.isDue($0) }
        ForEach(Array(shown.enumerated()), id: \.element.id) { index, row in
          if split, index == firstLater, index > 0 {
            Text("COMING UP").font(.system(size: 9, weight: .bold)).kerning(1.2)
              .foregroundStyle(Brand.ivory.opacity(0.45)).padding(.top, 4)
          }
          Link(destination: Links.contact(row.id)) { PersonRow(entry: entry, row: row) }
        }
      }
    }
  }
}

struct FollowUpsWidgetView: View {
  @Environment(\.widgetFamily) private var family
  let entry: FollowUpEntry

  var body: some View {
    switch family {
    case .accessoryCircular:
      ZStack {
        AccessoryWidgetBackground()
        VStack(spacing: -2) {
          Text("\(entry.dueCount)").font(.system(size: 22, weight: .semibold, design: .rounded))
          Text("due").font(.system(size: 10, weight: .medium))
        }
      }
      .widgetURL(Links.followUps)
      .accessibilityLabel("\(entry.dueCount) follow-ups due")
    case .accessoryRectangular:
      VStack(alignment: .leading, spacing: 1) {
        Text(entry.dueCount == 0 ? "All caught up" : "\(entry.dueCount) follow-up\(entry.dueCount == 1 ? "" : "s") due")
          .font(.headline).widgetAccentable()
        if let next = entry.rows.first, entry.dueCount > 0 {
          Text(next.name).font(.caption).privacySensitive()
          if let company = next.company { Text(company).font(.caption2).foregroundStyle(.secondary).privacySensitive() }
        } else {
          Text("CardKeep").font(.caption).foregroundStyle(.secondary)
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .widgetURL(Links.followUps)
    case .accessoryInline:
      Label(
        entry.dueCount == 0 ? "Follow-ups: all caught up" : "\(entry.dueCount) follow-up\(entry.dueCount == 1 ? "" : "s") due",
        systemImage: "person.crop.circle.badge.clock"
      )
      .widgetURL(Links.followUps)
    case .systemMedium:
      HStack(alignment: .top, spacing: 16) {
        VStack(alignment: .leading, spacing: 6) {
          Header()
          Spacer(minLength: 0)
          DueCount(entry: entry)
        }
        .frame(width: 112, alignment: .leading)
        PeopleList(entry: entry, limit: 3)
          .frame(maxHeight: .infinity, alignment: .center)
      }
      .widgetURL(Links.followUps)
    case .systemLarge:
      VStack(alignment: .leading, spacing: 12) {
        // With names: a compact count over the list. Without (all caught up, or names
        // hidden): the big count leads, as on the smaller sizes.
        let leadWithCount = entry.dueCount == 0 || entry.isPrivate || entry.snapshot == nil
        HStack(alignment: .firstTextBaseline) {
          Header()
          Spacer()
          if !leadWithCount {
            Text("\(entry.dueCount) due").font(.caption.weight(.semibold)).foregroundStyle(Brand.ivory.opacity(0.7))
          }
        }
        if leadWithCount { DueCount(entry: entry, big: 48) }
        PeopleList(entry: entry, limit: leadWithCount ? 4 : 6, split: !leadWithCount)
        Spacer(minLength: 0)
        let more = (entry.snapshot?.due.count ?? 0) - min(entry.rows.count, 6)
        if more > 0 && !entry.isPrivate {
          Text("\(more) more in CardKeep").font(.caption).foregroundStyle(Brand.ivory.opacity(0.5))
        }
      }
      .widgetURL(Links.followUps)
    default:
      VStack(alignment: .leading, spacing: 4) {
        Header()
        Spacer(minLength: 0)
        DueCount(entry: entry, big: entry.rows.isEmpty || entry.dueCount == 0 ? 44 : 38)
        if let next = entry.rows.first, entry.dueCount > 0, !entry.isPrivate {
          Text(next.name).font(.caption.weight(.semibold)).foregroundStyle(Brand.ivory).lineLimit(1)
            .padding(.top, 2)
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .widgetURL(Links.followUps)
    }
  }
}

struct FollowUpsWidget: Widget {
  var body: some WidgetConfiguration {
    StaticConfiguration(kind: "CardKeepFollowUps", provider: FollowUpProvider()) { entry in
      FollowUpsWidgetView(entry: entry)
        .containerBackground(for: .widget) { Brand.background }
    }
    .configurationDisplayName("Follow-ups")
    .description("Who you owe a follow-up today. Names stay off it while App lock is on.")
    .supportedFamilies([
      .systemSmall, .systemMedium, .systemLarge, .accessoryCircular, .accessoryRectangular, .accessoryInline,
    ])
  }
}

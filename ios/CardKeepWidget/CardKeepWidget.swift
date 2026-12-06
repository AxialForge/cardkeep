import AppIntents
import SwiftUI
import WidgetKit

// CardKeep's widgets: "Scan a card", one tap from the Home Screen, the Lock Screen, Control
// Center or the Action button straight into the camera for one card; and Follow-ups
// (FollowUpsWidget.swift), the only one that shows contact data, from a snapshot the app
// shares through the App Group.

enum Brand {
  static let charcoal = Color(red: 0x24 / 255, green: 0x23 / 255, blue: 0x1F / 255)
  static let ivory = Color(red: 0xF7 / 255, green: 0xF4 / 255, blue: 0xED / 255)
  static let orange = Color(red: 0xC4 / 255, green: 0x54 / 255, blue: 0x2D / 255)
  static let background = LinearGradient(
    colors: [charcoal, Color(red: 0x33 / 255, green: 0x31 / 255, blue: 0x2B / 255)],
    startPoint: .topLeading, endPoint: .bottomTrailing)
}

/// Links into the app; lib/app/app_links.dart decides which screen each opens.
enum Links {
  static let single = URL(string: "cardkeep:///scan?mode=single")!
  static let batch = URL(string: "cardkeep:///scan?mode=batch")!
  static let photos = URL(string: "cardkeep:///scan?mode=single&pick=1")!
  static let followUps = URL(string: "cardkeep:///followups")!
  static func contact(_ id: String) -> URL { URL(string: "cardkeep:///contact/\(id)") ?? followUps }
}

struct ScanEntry: TimelineEntry {
  let date: Date
}

struct ScanProvider: TimelineProvider {
  func placeholder(in context: Context) -> ScanEntry { ScanEntry(date: .now) }
  func getSnapshot(in context: Context, completion: @escaping (ScanEntry) -> Void) { completion(ScanEntry(date: .now)) }
  func getTimeline(in context: Context, completion: @escaping (Timeline<ScanEntry>) -> Void) {
    completion(Timeline(entries: [ScanEntry(date: .now)], policy: .never)) // nothing changes over time
  }
}

/// The card-in-a-viewfinder mark: a business card inside camera brackets.
private struct ScanMark: View {
  var size: CGFloat
  var body: some View {
    ZStack {
      Image(systemName: "viewfinder")
        .font(.system(size: size, weight: .light))
        .foregroundStyle(Brand.ivory.opacity(0.9))
      RoundedRectangle(cornerRadius: size * 0.06)
        .fill(Brand.orange)
        .frame(width: size * 0.52, height: size * 0.30)
        .overlay(alignment: .leading) {
          VStack(alignment: .leading, spacing: size * 0.035) {
            Capsule().fill(Brand.ivory).frame(width: size * 0.22, height: size * 0.035)
            Capsule().fill(Brand.ivory.opacity(0.7)).frame(width: size * 0.15, height: size * 0.03)
          }
          .padding(.leading, size * 0.06)
        }
    }
    .accessibilityHidden(true)
  }
}

struct ScanWidgetView: View {
  @Environment(\.widgetFamily) private var family
  let entry: ScanEntry

  var body: some View {
    switch family {
    case .accessoryCircular:
      ZStack {
        AccessoryWidgetBackground()
        Image(systemName: "person.text.rectangle").font(.system(size: 22, weight: .medium))
      }
      .widgetURL(Links.single)
      .accessibilityLabel("Scan a card")
    case .accessoryRectangular:
      HStack(spacing: 8) {
        Image(systemName: "person.text.rectangle").font(.system(size: 22, weight: .medium))
        VStack(alignment: .leading, spacing: 0) {
          Text("Scan a card").font(.headline).widgetAccentable()
          Text("CardKeep").font(.caption).foregroundStyle(.secondary)
        }
      }
      .widgetURL(Links.single)
    case .accessoryInline:
      Label("Scan a card", systemImage: "person.text.rectangle").widgetURL(Links.single)
    case .systemMedium:
      HStack(spacing: 14) {
        Link(destination: Links.single) {
          VStack(alignment: .leading, spacing: 6) {
            ScanMark(size: 54)
            Spacer(minLength: 0)
            Text("Scan a card").font(.system(.title3, design: .serif).weight(.semibold)).foregroundStyle(Brand.ivory)
            Text("Opens the camera").font(.caption).foregroundStyle(Brand.ivory.opacity(0.6))
          }
          .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        }
        VStack(spacing: 8) {
          shortcut("Batch", "rectangle.stack", Links.batch)
          shortcut("From photos", "photo.on.rectangle", Links.photos)
        }
        .frame(width: 128)
      }
    default:
      VStack(alignment: .leading, spacing: 4) {
        HStack {
          Text("CARDKEEP").font(.system(size: 10, weight: .bold)).kerning(1.4).foregroundStyle(Brand.orange)
          Spacer()
        }
        Spacer(minLength: 0)
        ScanMark(size: 50)
        Spacer(minLength: 0)
        Text("Scan a card").font(.system(.headline, design: .serif)).foregroundStyle(Brand.ivory)
      }
      .widgetURL(Links.single)
    }
  }

  private func shortcut(_ title: String, _ symbol: String, _ url: URL) -> some View {
    Link(destination: url) {
      HStack(spacing: 8) {
        Image(systemName: symbol).font(.system(size: 15, weight: .semibold)).foregroundStyle(Brand.orange)
        Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(Brand.ivory)
        Spacer(minLength: 0)
      }
      .padding(.horizontal, 12)
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      .background(Brand.ivory.opacity(0.09), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
  }
}

struct ScanWidget: Widget {
  var body: some WidgetConfiguration {
    StaticConfiguration(kind: "CardKeepScan", provider: ScanProvider()) { entry in
      ScanWidgetView(entry: entry)
        .containerBackground(for: .widget) { Brand.background }
    }
    .configurationDisplayName("Scan a card")
    .description("Open CardKeep straight to the camera for one card.")
    .supportedFamilies([.systemSmall, .systemMedium, .accessoryCircular, .accessoryRectangular, .accessoryInline])
  }
}

/// Opens CardKeep's camera for one card (runs in the extension, then hands iOS the link).
@available(iOS 18.0, *)
struct OpenScannerIntent: AppIntent {
  static let title: LocalizedStringResource = "Scan a card"
  static let description = IntentDescription("Opens CardKeep's camera for one card.")

  func perform() async throws -> some IntentResult & OpensIntent {
    .result(opensIntent: OpenURLIntent(Links.single))
  }
}

/// Control Center, the Lock Screen's controls and the Action button (iOS 18): one press opens
/// the camera for one card.
@available(iOS 18.0, *)
struct ScanControl: ControlWidget {
  var body: some ControlWidgetConfiguration {
    StaticControlConfiguration(kind: "CardKeepScanControl") {
      ControlWidgetButton(action: OpenScannerIntent()) {
        Label("Scan a card", systemImage: "person.text.rectangle")
      }
    }
    .displayName("Scan a card")
    .description("Open CardKeep's camera for one card.")
  }
}

@main
struct CardKeepWidgets: WidgetBundle {
  var body: some Widget {
    ScanWidget()
    FollowUpsWidget()
    if #available(iOS 18.0, *) {
      ScanControl()
    }
  }
}

import ParallaxLogic
import SwiftUI

struct CompanyReading: View {
  let item: Item
  let details: DiscoveryDetails
  let company: CompanyDetails
  let targets: [ProfileDestination]
  let open: (Item) -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: Measure.gap) {
      Text(verbatim: item.title).font(.system(.largeTitle, design: .serif, weight: .medium))
        .tracking(-0.5).accessibilityAddTraits(.isHeader).accessibilityIdentifier("Company title")
      if !company.label.isEmpty {
        Text(verbatim: company.label).font(TypeStyle.detail).foregroundStyle(Ink.secondary)
      }
    }
    ProfileGallery(item: item, details: details, entries: company.products, targets: targets, open: open)
    ReaderPassage(text: item.body)
    if let results = company.finance {
      Divider()
      RevenueBreakdown(results: results)
    }
    if let finding = company.finding { ProfileFinding(entry: finding) }
    VStack(spacing: 0) {
      Divider()
      ProfileSection(title: "Products and projects", symbol: "square.stack",
        entries: company.products, preview: company.products.prefix(3).map(\.title).joined(separator: " · "))
      ProfileSection(title: "Business and outlook", symbol: "chart.xyaxis.line",
        entries: [company.listing].compactMap { $0 } + company.business,
        preview: company.listing?.title)
      ProfileSection(title: "Launches and plans", symbol: "calendar",
        entries: company.news, preview: company.news.first?.title)
      ProfileSection(title: "Founders and leaders", symbol: "person.2",
        entries: company.people, preview: company.people.prefix(2).map(\.title).joined(separator: " · "))
      ProfileSection(title: "Working here", symbol: "briefcase",
        entries: company.work, preview: company.work.first?.title)
      ProfileSection(title: "Partners and peers", symbol: "point.3.connected.trianglepath.dotted",
        entries: company.connections)
    }
  }
}

private struct RevenueBreakdown: View {
  let results: CompanyDetails.Results
  @State private var profit = false
  @Environment(\.accessibilityReduceMotion) private var reduce
  @Environment(\.dynamicTypeSize) private var size
  private let colors = [Ink.Data.water, Ink.Figure.gold, Ink.Data.strength, Ink.Data.walking, Ink.Figure.rose]

  var body: some View {
    let shares = results.shares(profit: profit)
    let segments = results.segments ?? []
    VStack(alignment: .leading, spacing: Measure.inset) {
      HStack {
        Text(verbatim: results.period).font(TypeStyle.filter).foregroundStyle(Ink.secondary)
        Spacer(minLength: 8)
        if let url = URL(string: results.url), AnswerMedia.canEmbed(url) {
          Link(destination: url) {
            Label("Results", systemImage: "arrow.up.right").font(TypeStyle.filter)
              .frame(minHeight: Measure.hit)
          }
        }
      }
      if !results.shares(profit: true).isEmpty {
        Picker("Breakdown", selection: $profit) {
          Text("Revenue").tag(false)
          Text("Gross profit").tag(true)
        }.pickerStyle(.segmented).accessibilityIdentifier("Business breakdown")
      }
      VStack(alignment: .leading, spacing: Measure.tight) {
        if results.shares(profit: true).isEmpty {
          Text("Revenue").font(TypeStyle.detail).foregroundStyle(Ink.secondary)
        }
        Text(results.amount(profit ? results.grossProfit ?? 0 : results.revenue))
          .font(.system(.title, design: .serif, weight: .medium)).monospacedDigit()
          .accessibilityIdentifier("Reported total")
        if !profit, let growth = results.growth {
          Text(growth.formatted(.number.sign(strategy: .always(includingZero: false))) + "% year on year")
            .font(TypeStyle.detail).foregroundStyle(Ink.secondary)
        }
      }.accessibilityElement(children: .combine)
      if !shares.isEmpty {
        GeometryReader { proxy in
          HStack(spacing: 0) {
            ForEach(shares.indices, id: \.self) { i in
              Rectangle().fill(colors[i % colors.count])
                .frame(width: proxy.size.width * shares[i] / shares.reduce(0, +))
            }
          }
          .clipShape(Capsule()).animation(reduce ? nil : .easeInOut(duration: 0.35), value: profit)
        }.frame(height: 14).accessibilityHidden(true)
        ForEach(shares.indices, id: \.self) { i in
          let segment = segments[i]
          let layout = size.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: Measure.tight))
            : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: Measure.gap))
          layout {
            HStack(alignment: .firstTextBaseline, spacing: Measure.gap) {
              Circle().fill(colors[i % colors.count]).frame(width: 9, height: 9)
                .accessibilityHidden(true)
              Text(verbatim: segment.title).frame(maxWidth: .infinity, alignment: .leading)
            }
            Text(results.amount(profit ? segment.grossProfit ?? 0 : segment.revenue))
              .foregroundStyle(Ink.secondary)
            Text(shares[i].formatted(.percent.precision(.fractionLength(0...1))))
              .fontWeight(.medium)
          }.font(TypeStyle.detail.monospacedDigit()).accessibilityElement(children: .combine)
        }
      }
      if let net = results.netIncome {
        Text((net < 0 ? "Net loss  " : "Net income  ") + results.amount(abs(net)))
          .font(TypeStyle.filter).foregroundStyle(Ink.secondary)
      }
    }.sensoryFeedback(Feedback.selection, trigger: profit)
  }
}

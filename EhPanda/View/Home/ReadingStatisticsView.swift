import SwiftUI

struct ReadingStatisticsView: View {
    private typealias Strings = L10n.Localizable.Session
    @Bindable var statistics: ReadingStatistics
    @Environment(\.calendar) private var calendar
    @State private var period: Calendar.Component = .month
    @State private var date = Date.now
    @State private var clearing = false

    private var range: DateInterval {
        calendar.dateInterval(of: period, for: date) ?? DateInterval(start: date, duration: 0)
    }

    private var heading: String {
        switch period {
        case .day: date.formatted(.dateTime.year().month().day())
        case .weekOfYear: (range.start..<range.end.addingTimeInterval(-1)).formatted(.interval.month().day())
        default: date.formatted(.dateTime.year().month(.wide))
        }
    }

    private func move(_ offset: Int) {
        if let next = calendar.date(byAdding: period, value: offset, to: range.start) { date = next }
    }

    var body: some View {
        let summary = statistics.ledger.summary(in: range, calendar: calendar)
        Form {
            Section {
                Toggle(Strings.track, isOn: $statistics.enabled)
            } footer: {
                Text(Strings.trackNotice)
            }
            if statistics.saveFailed {
                Label(L10n.Localizable.ErrorView.Title.tryLater, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.red)
            }
            if statistics.enabled || !statistics.ledger.days.isEmpty {
                Section {
                    Picker(Strings.statistics, selection: $period) {
                        Text(Strings.day).tag(Calendar.Component.day)
                        Text(Strings.week).tag(Calendar.Component.weekOfYear)
                        Text(Strings.month).tag(Calendar.Component.month)
                    }
                    .pickerStyle(.segmented)
                    HStack {
                        Button(Strings.earlier, systemImage: "chevron.left") { move(-1) }
                        Spacer()
                        Text(heading).font(.headline)
                        Spacer()
                        Button(Strings.later, systemImage: "chevron.right") { move(1) }
                            .disabled(range.end > Date.now)
                    }
                    .buttonStyle(.borderless)
                    .labelStyle(.iconOnly)
                    .alignmentGuide(.listRowSeparatorLeading) { $0[.leading] }
                    LabeledContent(Strings.duration) {
                        Text(Duration.seconds(Int(summary.seconds)), format: .time(pattern: .hourMinuteSecond))
                            .font(.title3.bold().monospacedDigit())
                    }
                    if period != .day { calendarGrid }
                    LabeledContent(L10n.Localizable.Beta.comics, value: summary.books.count.formatted())
                    LabeledContent(Strings.pages, value: summary.pages.formatted())
                    LabeledContent(L10n.Localizable.Books.finished, value: summary.finished.count.formatted())
                    if period != .day {
                        LabeledContent(Strings.streak, value: summary.longestStreak.formatted())
                    }
                }
                breakdown(L10n.Localizable.GalleryInfosView.Title.language, values: summary.languages) {
                    Language(rawValue: $0)?.value ?? $0
                }
                breakdown(L10n.Localizable.GalleryInfosView.Title.category, values: summary.categories) {
                    Category(rawValue: $0)?.value ?? $0
                }
            }
            if statistics.saveFailed || !statistics.ledger.days.isEmpty {
                Button(Strings.clearStats, role: .destructive) { clearing = true }
                    .confirmationDialog(Strings.clearStats, isPresented: $clearing, titleVisibility: .visible) {
                        Button(L10n.Localizable.ConfirmationDialog.Button.clear, role: .destructive) {
                            statistics.clear()
                        }
                    }
            }
        }
        .appNavigationTitle(Strings.statistics)
        .task { await statistics.load() }
    }

    private var calendarGrid: some View {
        let count = calendar.dateComponents([.day], from: range.start, to: range.end).day ?? 0
        let offset = (calendar.component(.weekday, from: range.start) - calendar.firstWeekday + 7) % 7
        return LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: 7), spacing: 6) {
            ForEach(0..<7, id: \.self) { index in
                Text(calendar.veryShortStandaloneWeekdaySymbols[(calendar.firstWeekday - 1 + index) % 7])
                    .foregroundStyle(.secondary)
            }
            ForEach(-offset..<count, id: \.self) { index in
                if index < 0 {
                    Color.clear
                } else if let day = calendar.date(byAdding: .day, value: index, to: range.start) {
                    let seconds = statistics.ledger.days[day]?.seconds
                    Button {
                        date = day
                        period = .day
                    } label: {
                        Text(day, format: .dateTime.day())
                            .frame(maxWidth: .infinity, minHeight: 34)
                            .background(.tint.opacity(seconds.map { min(0.38, 0.1 + $0 / 7200) } ?? 0),
                                        in: .rect(cornerRadius: 6))
                    }
                    .buttonStyle(.plain)
                    .disabled(day > Date.now)
                    .accessibilityLabel(Text(day, format: .dateTime.month().day()))
                    .accessibilityValue(Text(Duration.seconds(Int(seconds ?? 0)), format: .units()))
                }
            }
        }
        .font(.footnote.monospacedDigit())
    }

    @ViewBuilder
    private func breakdown(_ title: String, values: [String: Int], name: @escaping (String) -> String) -> some View {
        if !values.isEmpty {
            Section(title) {
                ForEach(values.keys.sorted {
                    let left = values[$0] ?? 0, right = values[$1] ?? 0
                    return left == right ? $0 < $1 : left > right
                }, id: \.self) { key in
                    LabeledContent(name(key), value: (values[key] ?? 0).formatted())
                }
            }
        }
    }
}

import SwiftUI

/// Lists reports saved by `CrashReporter`. Removing this screen leaves collection intact.
struct CrashReportsView: View {
    var store = CrashReportStore.standard
    @State private var reports: [CrashReport] = []

    var body: some View {
        List {
            if reports.isEmpty {
                ContentUnavailableView(
                    "No Crash Reports",
                    systemImage: "checkmark.shield",
                    description: Text("MetricKit delivers crashes on the next launch, sometimes a day later.")
                )
            }
            ForEach(reports) { report in
                NavigationLink {
                    CrashReportDetailView(report: report)
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text(report.date.formatted(date: .abbreviated, time: .shortened))
                            Text(report.source == .metricKit ? "metrickit" : "exception")
                                .padding(.horizontal, 4)
                                .background(.quaternary, in: .rect(cornerRadius: 3))
                        }
                        .font(.caption2.monospaced())
                        .foregroundStyle(.secondary)
                        Text(report.title).fontWeight(.semibold)
                        Text(report.subtitle).font(.caption.monospaced()).lineLimit(2).foregroundStyle(.secondary)
                    }
                }
            }
            .onDelete { offsets in
                offsets.map { reports[$0] }.forEach(store.delete)
                reports.remove(atOffsets: offsets)
            }
        }
        .font(.footnote)
        .navigationTitle("Crash Reports")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if !reports.isEmpty {
                Button(role: .destructive) {
                    store.deleteAll()
                    reports = []
                } label: { Image(systemName: "trash") }
            }
        }
        .task { reports = store.load() }
        .refreshable { reports = store.load() }
    }
}

private struct CrashReportDetailView: View {
    let report: CrashReport

    var body: some View {
        ScrollView([.vertical, .horizontal]) {
            Text(report.detail)
                .font(.caption2.monospaced())
                .textSelection(.enabled)
                .padding()
        }
        .navigationTitle(report.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ShareLink(item: report.detail) { Image(systemName: "square.and.arrow.up") }
        }
    }
}

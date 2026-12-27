import SpeedRacerCore
import SwiftUI

/// The row in the sidebar of Models and of Image Models that leads to the downloads, with how many there are.
struct DownloadsLabel: View {
    @Environment(AppState.self) private var state

    var body: some View {
        Label("Downloads", systemImage: "arrow.down.circle")
            .badge(state.runningDownloads + state.failedDownloads)
    }
}

/// Everything that is being downloaded, wherever in the app it was started: chat models, image models, add-ons, the
/// files models share and the engines. A download that failed waits here to be tried again, and the ones that got done
/// since the app was opened are listed under them.
struct DownloadsPane: View {
    @Environment(AppState.self) private var state

    var body: some View {
        let list = state.downloadList, engines = engines
        if list.isEmpty, engines.isEmpty, state.finishedDownloads.isEmpty {
            ContentUnavailableView {
                Label("No Downloads", systemImage: "arrow.down.circle")
            } description: {
                Text("A model, an add-on or the files a model needs show here while they are downloaded, with how far each has got. Start one from a repository on the left.")
            }
        } else {
            List {
                if !list.isEmpty || !engines.isEmpty {
                    Section {
                        ForEach(engines, id: \.name) { engine in
                            EngineDownloadRow(name: engine.name, fraction: engine.fraction)
                                .padding(.vertical, 4)
                        }
                        ForEach(list, id: \.id) { item in
                            DownloadRow(id: item.id, download: item.state)
                                .padding(.vertical, 4)
                        }
                    } header: {
                        Text(heading(list.map(\.state), engines: engines.count))
                    }
                }
                if !state.finishedDownloads.isEmpty {
                    Section {
                        ForEach(state.finishedDownloads) { done in
                            FinishedDownloadRow(done: done)
                                .padding(.vertical, 4)
                        }
                    } header: {
                        HStack {
                            Text("Finished since SpeedRacer was opened")
                            Spacer()
                            Button("Clear") { state.finishedDownloads = [] }
                                .buttonStyle(.borderless)
                                .font(.caption)
                                .help("Take these off the list. What was downloaded stays, under Installed.")
                        }
                    } footer: {
                        Text("What was downloaded is under Installed.")
                    }
                }
            }
        }
    }

    /// The engines that are being fetched. They are small, and are fetched whole or not at all.
    private var engines: [(name: String, fraction: Double)] {
        var found: [(name: String, fraction: Double)] = []
        if case .downloading(let fraction) = state.engineInstall { found.append(("Chat engine (llama.cpp)", fraction)) }
        if case .downloading(let fraction) = state.images.engineInstall { found.append(("Image engine (stable-diffusion.cpp)", fraction)) }
        return found
    }

    /// "2 downloading · 3.1 of 12.4 GB · 14.2 MB/s · 11 min left · 1 stopped"
    private func heading(_ downloads: [DownloadState], engines: Int) -> String {
        let running = downloads.filter(\.isRunning), stopped = downloads.count - running.count
        var parts: [String] = []
        if !running.isEmpty || engines > 0 {
            parts.append("\(running.count + engines) downloading")
            let total = running.reduce(0) { $0 + $1.total }, written = running.reduce(0) { $0 + $1.written }
            let rate = running.reduce(0) { $0 + $1.bytesPerSecond }
            if total > 0 { parts.append("\(ByteFormat.gigabytes(written)) of \(ByteFormat.gigabytes(total))") }
            if rate > 0 {
                parts.append(Format.rate(rate))
                if let left = Format.remaining(bytes: total - written, rate: rate) { parts.append(left) }
            }
        }
        if stopped > 0 { parts.append("\(stopped) stopped") }
        return parts.joined(separator: " · ")
    }
}

/// One download: what it is, how far it has got, and the way to stop it or to try it again.
private struct DownloadRow: View {
    @Environment(AppState.self) private var state
    let id: String
    let download: DownloadState

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: download.isRunning ? "arrow.down.circle" : "exclamationmark.triangle")
                .font(.title2)
                .foregroundStyle(download.isRunning ? AnyShapeStyle(.tint) : AnyShapeStyle(.orange))
                .frame(width: 30)
            VStack(alignment: .leading, spacing: 4) {
                Text(download.name.isEmpty ? "A download" : download.name)
                    .font(.headline)
                    .lineLimit(1)
                    .truncationMode(.middle)
                if !download.kind.isEmpty {
                    Text(download.kind)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                switch download.status {
                case .downloading:
                    ProgressView(value: download.fraction)
                    Text(download.progressText)
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                case .failed(let message):
                    Text(message)
                        .font(.caption)
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                    Text(stoppedText)
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            switch download.status {
            case .downloading:
                Button("Cancel") { state.cancelDownload(id) }
                    .help("Stop this download and throw away what it fetched")
            case .failed:
                Button("Retry") { state.retryDownload(id) }
                    .help("Carry on from where it stopped")
                Button("Remove") { state.cancelDownload(id) }
                    .help("Take it off the list and throw away what it fetched")
            }
        }
        .accessibilityElement(children: .contain)
    }

    private var stoppedText: String {
        download.written > 0
            ? "Stopped at \(Int(download.fraction * 100))%, \(ByteFormat.gigabytes(download.written)) of \(ByteFormat.gigabytes(download.total)). Retry carries on from there."
            : "Nothing was fetched of its \(ByteFormat.gigabytes(download.total))."
    }
}

/// An engine on its way. There is nothing to stop: it is small and is put in place only when it is whole.
private struct EngineDownloadRow: View {
    let name: String
    let fraction: Double

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "arrow.down.circle")
                .font(.title2)
                .foregroundStyle(.tint)
                .frame(width: 30)
            VStack(alignment: .leading, spacing: 4) {
                Text(name).font(.headline)
                Text("From GitHub")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                ProgressView(value: min(1, max(0, fraction)))
                Text("\(Int(fraction * 100))%")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        }
    }
}

private struct FinishedDownloadRow: View {
    let done: FinishedDownload

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "checkmark.circle.fill")
                .font(.title2)
                .foregroundStyle(.green)
                .frame(width: 30)
            VStack(alignment: .leading, spacing: 4) {
                Text(done.name.isEmpty ? "A download" : done.name)
                    .font(.headline)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text([done.kind, ByteFormat.gigabytes(done.bytes), "finished at \(done.finished.formatted(date: .omitted, time: .shortened))"]
                    .filter { !$0.isEmpty }.joined(separator: " · "))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
    }
}

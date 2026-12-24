import AppKit
import CoreImage
import SpeedRacerCore
import SwiftUI

/// Settings → Phone: turns on the page a phone can use the app through, and shows the code that connects one.
struct PhoneSettingsTab: View {
    @Environment(AppState.self) private var state
    /// The ways to reach this Mac, read when the tab comes into sight.
    @ViewState private var hosts: [String] = []
    @ViewState private var host = ""
    @ViewState private var port = ""
    @ViewState private var hasCopied = false

    var body: some View {
        @Bindable var state = state
        let phone = state.settings.phone
        Form {
            Section {
                Toggle("Use SpeedRacer from a phone", isOn: isOn)
                if phone.isOn {
                    LabeledContent("Status") { status }
                    if state.phone.reach == .blocked {
                        VStack(alignment: .leading, spacing: 8) {
                            Label("This Mac's firewall is keeping phones out.", systemImage: "exclamationmark.triangle.fill")
                                .foregroundStyle(.orange)
                            Text("In System Settings, open Network, then Firewall, then Options. Add SpeedRacer to the list and set it to allow incoming connections. macOS may ask again after SpeedRacer is updated.")
                                .font(.callout)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                            HStack {
                                Button("Open Network Settings") {
                                    if let pane = URL(string: "x-apple.systempreferences:com.apple.Network-Settings.extension") { NSWorkspace.shared.open(pane) }
                                }
                                Button("Check Again") { state.phone.checkReach() }
                            }
                        }
                    }
                }
            } footer: {
                Text("Opens a page on your network where a phone can chat and make pictures with the models on this Mac. Everything still runs here: the phone is one more screen. SpeedRacer has to be open and this Mac awake.")
                    .foregroundStyle(.secondary)
            }
            if phone.isOn, case .on = state.phone.status, !host.isEmpty {
                Section {
                    HStack(alignment: .top, spacing: 16) {
                        if let code = QRCode.image(for: phone.link(host: host)) {
                            Image(nsImage: code)
                                .interpolation(.none)
                                .resizable()
                                .frame(width: 148, height: 148)
                                .padding(6)
                                .background(.white, in: RoundedRectangle(cornerRadius: 6))
                                .accessibilityLabel("Code that connects a phone")
                        }
                        VStack(alignment: .leading, spacing: 8) {
                            Text("Point the phone's camera at the code and open the link it finds.")
                            if hosts.count > 1 {
                                Picker("Address", selection: $host) {
                                    ForEach(hosts, id: \.self) { Text($0).tag($0) }
                                }
                                .help("The name stays the same from day to day. If the phone cannot find it, as some Android phones cannot, choose a number.")
                            }
                            Button(hasCopied ? "Copied" : "Copy Link") {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(phone.link(host: host), forType: .string)
                                hasCopied = true
                            }
                            .help("For sending the link to the phone another way")
                        }
                    }
                } header: {
                    Text("Connect a phone")
                } footer: {
                    Text("The phone has to be on the same Wi-Fi as this Mac. The code holds a key, and whoever has it can use your models and see your chats and pictures. The connection is not encrypted, so use this on a network you trust, not on public Wi-Fi.")
                        .foregroundStyle(.secondary)
                }
            }
            if phone.isOn {
                Section {
                    Toggle("Keep this Mac awake while this is on", isOn: $state.settings.phone.keepsAwake)
                    LabeledContent("Port") {
                        HStack {
                            TextField("Port", text: $port)
                                .labelsHidden()
                                .frame(width: 70)
                                .multilineTextAlignment(.trailing)
                                .onSubmit(usePort)
                            Button("Use", action: usePort)
                                .disabled(Int(port) == phone.port || Int(port).map(PhoneSettings.portRange.contains) != true)
                        }
                    }
                    Button("Make a New Key") {
                        state.settings.phone.key = WebKey.make()
                        hasCopied = false
                    }
                } footer: {
                    Text("A sleeping Mac does not answer a phone. A new key disconnects every phone until it scans the new code.")
                        .foregroundStyle(.secondary)
                }
            }
        }
        .formStyle(.grouped)
        .onAppear(perform: lookUp)
        .onChange(of: phone.isOn) { lookUp() }
        .onChange(of: phone.port) { hasCopied = false }
        .onChange(of: host) { hasCopied = false }
    }

    /// Turning the page on for the first time makes its key.
    private var isOn: Binding<Bool> {
        Binding {
            state.settings.phone.isOn
        } set: { isOn in
            var phone = state.settings.phone
            phone.isOn = isOn
            if isOn, phone.key.isEmpty { phone.key = WebKey.make() }
            state.settings.phone = phone
        }
    }

    @ViewBuilder private var status: some View {
        switch state.phone.status {
        case .off, .starting:
            Text("Starting…").foregroundStyle(.secondary)
        case .on(let port):
            if state.phone.reach == .blocked {
                Text("On, at port \(String(port)), but out of reach").foregroundStyle(.secondary)
            } else {
                Label("On, at port \(String(port))", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
            }
        case .failed(let reason):
            Label(reason, systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
        }
    }

    private func lookUp() {
        // Looked at again each time the tab is opened, since the firewall may have been set meanwhile.
        state.phone.checkReach()
        hosts = LocalAddresses.hosts
        if !hosts.contains(host) { host = hosts.first ?? "" }
        port = String(state.settings.phone.port)
    }

    private func usePort() {
        guard let number = Int(port), PhoneSettings.portRange.contains(number) else { return }
        state.settings.phone.port = number
    }
}

/// Draws the square code a phone's camera reads a link from.
enum QRCode {
    static func image(for text: String) -> NSImage? {
        guard let filter = CIFilter(name: "CIQRCodeGenerator") else { return nil }
        filter.setValue(Data(text.utf8), forKey: "inputMessage")
        filter.setValue("M", forKey: "inputCorrectionLevel")
        guard let output = filter.outputImage, let image = CIContext().createCGImage(output, from: output.extent) else { return nil }
        // One pixel per square of the code. The view that shows it enlarges it without blurring.
        return NSImage(cgImage: image, size: NSSize(width: image.width, height: image.height))
    }
}

import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct ConnectView: View {
    @StateObject private var settings = RPSettings()
    @State private var showPlayer = false
    @State private var showImporter = false
    @State private var message = ""
    @State private var fetching = false
    @State private var keysNote = ""
    @State private var keysOK = false

    var body: some View {
        NavigationView {
            Form {
                Section(header: Text("PS3"), footer: Text("On the PS3 open Network > Remote Play before connecting.")) {
                    TextField("PS3 IP address", text: $settings.host)
                        .keyboardType(.numbersAndPunctuation)
                        .autocapitalization(.none)
                        .disableAutocorrection(true)
                }
                Section(header: Text("Registration keys"),
                        footer: Text("On the PS3 open File Manager > Tools > Remote Play, register this phone, restart the PS3, then tap Get keys from PS3. (Or make ps3rp.json on a computer with tools/ps3rp.py.)")) {
                    TextField("Device ID (32 hex digits)", text: $settings.pspID)
                        .autocapitalization(.none)
                        .disableAutocorrection(true)
                    TextField("Key (32 hex digits)", text: $settings.pkey)
                        .autocapitalization(.none)
                        .disableAutocorrection(true)
                    TextField("Device MAC (12 hex digits)", text: $settings.mac)
                        .autocapitalization(.none)
                        .disableAutocorrection(true)
                    TextField("Nickname", text: $settings.nickname)
                        .disableAutocorrection(true)
                    Button(action: fetchKeys) {
                        HStack {
                            Text(fetching ? "Getting keys…" : "Get keys from PS3 (File Manager)")
                            Spacer()
                            if fetching { ProgressView() }
                        }
                    }
                    .disabled(fetching)
                    if !keysNote.isEmpty {
                        Text(keysNote).font(.footnote).foregroundColor(keysOK ? .green : .red)
                    }
                    Button("Import ps3rp.json file") { showImporter = true }
                    Button("Paste ps3rp.json from clipboard") { pasteKeys() }
                }
                Section(header: Text("Quality")) {
                    Picker("Bitrate", selection: $settings.bitrate) {
                        Text("256 kbps").tag(256000)
                        Text("384 kbps").tag(384000)
                        Text("512 kbps").tag(512000)
                        Text("768 kbps").tag(768000)
                        Text("1024 kbps").tag(1024000)
                    }
                }
                Section {
                    Button(action: connect) {
                        Text("Connect").bold().frame(maxWidth: .infinity)
                    }
                    if !message.isEmpty {
                        Text(message).font(.footnote).foregroundColor(.red)
                    }
                }
            }
            .navigationTitle("PS3 Remote Play")
        }
        .navigationViewStyle(StackNavigationViewStyle())
        .fileImporter(isPresented: $showImporter, allowedContentTypes: [UTType.json, UTType.plainText, UTType.data]) { result in
            switch result {
            case .success(let url):
                importFile(url)
            case .failure:
                message = "Could not open that file."
            }
        }
        .fullScreenCover(isPresented: $showPlayer) {
            PlayerScreen(settings: settings) { text in
                message = text
                showPlayer = false
            }
            .ignoresSafeArea()
        }
    }

    private func connect() {
        if let problem = settings.problem {
            message = problem
            return
        }
        message = ""
        showPlayer = true
    }

    /// File Manager (CRPK00001) on the PS3 serves the keys it registered at /api/rpkeys (phone link, port 8080).
    private func fetchKeys() {
        let host = settings.trimmedHost
        guard !host.isEmpty, let url = URL(string: "http://\(host):8080/api/rpkeys") else {
            keysOK = false; keysNote = "Enter the PS3 IP address first (top of this screen)."
            return
        }
        fetching = true
        keysNote = ""
        var req = URLRequest(url: url)
        req.timeoutInterval = 6
        URLSession.shared.dataTask(with: req) { data, response, error in
            DispatchQueue.main.async {
                fetching = false
                let text = data.flatMap { String(data: $0, encoding: .utf8) } ?? ""
                let code = (response as? HTTPURLResponse)?.statusCode ?? 0
                if error != nil || code == 0 {
                    keysOK = false; keysNote = "The PS3 did not answer at \(host):8080. Open File Manager on the PS3 (Tools > Remote Play) and keep it open."
                } else if code != 200 {
                    keysOK = false; keysNote = "No keys on the PS3 yet. In File Manager: Tools > Remote Play, press ✕ twice, restart the PS3."
                } else if settings.importJSON(text) {
                    keysOK = true; keysNote = "Keys imported ✓  Now open Network > Remote Play on the PS3 and tap Connect."
                } else {
                    keysOK = false; keysNote = "The PS3 sent no usable keys."
                }
            }
        }.resume()
    }

    private func pasteKeys() {
        let text = UIPasteboard.general.string ?? ""
        message = settings.importJSON(text) ? "" : "The clipboard does not hold a ps3rp.json."
    }

    private func importFile(_ url: URL) {
        let scoped = url.startAccessingSecurityScopedResource()
        defer {
            if scoped { url.stopAccessingSecurityScopedResource() }
        }
        guard let text = try? String(contentsOf: url, encoding: .utf8) else {
            message = "Could not read that file."
            return
        }
        message = settings.importJSON(text) ? "" : "That file does not hold Remote Play keys."
    }
}

/// Hosts the UIKit player inside SwiftUI.
struct PlayerScreen: UIViewControllerRepresentable {
    let settings: RPSettings
    let onClose: (String) -> Void

    func makeUIViewController(context: Context) -> PlayerViewController {
        let controller = PlayerViewController()
        controller.config = PlayerConfig(host: settings.trimmedHost, pspID: settings.pspID, pkey: settings.pkey,
                                         mac: settings.mac, nickname: settings.nickname, bitrate: settings.bitrate)
        controller.onClose = onClose
        return controller
    }

    func updateUIViewController(_ uiViewController: PlayerViewController, context: Context) {}
}

import SwiftUI
import PhotosUI
import UIKit

/// The detail page's "more" button: keep a season downloaded, change the cover and background
/// (same as Qt's DlPickDialog and ArtDialog).
struct DetailMoreMenu: View {
    let isSeries: Bool
    @State private var keep = false
    @State private var art = false
    private var core: Core { Core.shared }

    var body: some View {
        Menu {
            if isSeries {
                Button {
                    core.cmd(["cmd": "dl_open"]) { r in
                        if r["ok"].bool || r["ok"].isNull { keep = true } else { Core.shared.toast = r["error"].str }
                    }
                } label: { Label(T("Keep downloaded"), systemImage: "arrow.down.circle") }
            }
            Button { art = true } label: { Label(T("Cover and background"), systemImage: "photo.on.rectangle") }
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 17, weight: .semibold))
                .frame(width: Grid.touch, height: Grid.touch)
        }
        .modifier(PlainGlass())
        .buttonBorderShape(.circle)
        .accessibilityLabel(T("More"))
        .sheet(isPresented: $keep, onDismiss: { core.cmd(["cmd": "dl_close"]) }) { KeepSheet(open: $keep) }
        .sheet(isPresented: $art) { ArtSheet() }
    }
}

/// Keep downloaded: pick the season(s) and the torrent with the files; it downloads in the background.
private struct KeepSheet: View {
    @Binding var open: Bool
    @State private var pick: JSON = .null
    @State private var extra: Set<Int> = []
    @State private var allEpisodes = false
    private var core: Core { Core.shared }

    var body: some View {
        NavigationStack {
            List {
                let seasons = pick["seasons"].arr.map(\.int)
                let season = pick["season"].int
                Section {
                    Picker(T("Season"), selection: Binding(get: { season }, set: { s in
                        core.cmd(["cmd": "dl_load_streams", "season": s]) { _ in Task { await reload() } }
                    })) {
                        ForEach(seasons, id: \.self) { s in Text(s == 0 ? T("Specials") : T("Season") + " \(s)").tag(s) }
                    }
                    ForEach(seasons.filter { $0 != season }, id: \.self) { s in
                        Toggle(T("Also season") + " \(s)", isOn: Binding(get: { extra.contains(s) }, set: { on in
                            if on { extra.insert(s) } else { extra.remove(s) }
                            if on && pick["keeping"].bool { core.cmd(["cmd": "dl_add_season", "season": s, "episodes": allEpisodes ? "all" : "next"]) }
                        }))
                    }
                    Picker(T("Episodes"), selection: $allEpisodes) {
                        Text(T("After the last watched")).tag(false)
                        Text(T("All")).tag(true)
                    }
                }
                Section(T("Choose the torrent with the files you want")) {
                    if pick["loading"].bool { HStack { ProgressView(); Text(T("Looking for sources…")).foregroundStyle(.secondary) } }
                    ForEach(Array(pick["list"].arr.enumerated()), id: \.offset) { i, s in
                        Button {
                            core.cmd(["cmd": "dl_start", "index": i, "seasons": [season] + extra.sorted(), "episodes": allEpisodes ? "all" : "next"])
                            open = false
                        } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(s["headline"].str.isEmpty ? s["name"].str : s["headline"].str)
                                    .font(.subheadline.weight(.semibold)).lineLimit(3)
                                let info = [s["quality"].str, s["sizeText"].str, s["seeders"].isNull ? "" : "👤 \(s["seeders"].int)", s["addon"].str].filter { !$0.isEmpty }
                                if !info.isEmpty { Text(info.joined(separator: " · ")).font(.caption).foregroundStyle(.secondary) }
                            }
                            .frame(maxWidth: .infinity, minHeight: Grid.touch, alignment: .leading)
                        }
                        .tint(.primary)
                    }
                    ForEach(pick["errors"].arr.map(\.str), id: \.self) { e in Text(e).font(.footnote).foregroundStyle(.red) }
                    if !pick["loading"].bool && pick["list"].arr.isEmpty && pick["errors"].arr.isEmpty {
                        Text(T("No sources found.")).foregroundStyle(.secondary)
                    }
                }
            }
            .navigationTitle(T("Keep downloaded"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button(T("Close")) { open = false } } }
        }
        .task {
            while !Task.isCancelled {
                await reload()
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    private func reload() async { pick = await core.state("dlpick") }
}

/// Cover and background: a picture from Photos (cut to the right shape and size), hide, or restore the original.
private struct ArtSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var item: PhotosPickerItem?
    @State private var which = "poster"
    @State private var picking = false
    @State private var error: String?
    private var core: Core { Core.shared }
    private var art: JSON { core.detail["art"] }

    var body: some View {
        NavigationStack {
            List {
                ForEach(["poster", "background"], id: \.self) { w in
                    let poster = w == "poster"
                    let url = art[w].str
                    let hidden = url == "none"
                    Section(poster ? T("Cover") : T("Background")) {
                        HStack(alignment: .top, spacing: 12) {
                            RemoteImage(url: hidden ? nil : art[w].url)
                                .frame(width: poster ? 80 : 142, height: poster ? 120 : 80)
                                .clipShape(RoundedRectangle(cornerRadius: 8))
                            Text(poster ? T("Best shape: tall cover, up to 600 × 900 px") : T("Best shape: wide wallpaper, up to 1920 × 1080 px"))
                                .font(.footnote).foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Button { which = w; picking = true } label: { Label(T("Choose an image…"), systemImage: "photo") }
                            .frame(minHeight: Grid.touch)
                        Button {
                            core.cmd(hidden ? ["cmd": "set_art", "which": w, "reset": true] : ["cmd": "set_art", "which": w, "value": "none"])
                        } label: { Label(hidden ? T("Show again") : T("Hide"), systemImage: hidden ? "eye" : "eye.slash") }
                            .frame(minHeight: Grid.touch)
                        if art["override"].bool {
                            Button { core.cmd(["cmd": "set_art", "which": w, "reset": true]) } label: {
                                Label(T("Restore original"), systemImage: "arrow.uturn.backward")
                            }
                            .frame(minHeight: Grid.touch)
                        }
                    }
                }
                if let error { Text(error).font(.footnote).foregroundStyle(.red) }
            }
            .navigationTitle(T("Cover and background"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button(T("Done")) { dismiss() } } }
            .photosPicker(isPresented: $picking, selection: $item, matching: .images)
            .onChange(of: item) { _, it in
                guard let it else { return }
                Task {
                    defer { item = nil }
                    guard let data = try? await it.loadTransferable(type: Data.self), let img = UIImage(data: data) else {
                        error = T("Could not read that image."); return
                    }
                    save(img)
                }
            }
        }
    }

    /// Automatic fit, like Qt: cut the edges evenly to the shape, then shrink to the size the app needs.
    private func save(_ img: UIImage) {
        let poster = which == "poster"
        let tw: CGFloat = poster ? 600 : 1920, th: CGFloat = poster ? 900 : 1080
        let ratio = tw / th
        let iw = img.size.width, ih = img.size.height
        var cw = iw, ch = ih
        if iw / ih > ratio { cw = ih * ratio } else { ch = iw / ratio }
        let scale = min(1, tw / cw)
        let out = CGSize(width: (cw * scale).rounded(), height: (ch * scale).rounded())
        let fmt = UIGraphicsImageRendererFormat(); fmt.scale = 1
        let pic = UIGraphicsImageRenderer(size: out, format: fmt).image { _ in
            img.draw(in: CGRect(x: -(iw - cw) / 2 * scale, y: -(ih - ch) / 2 * scale, width: iw * scale, height: ih * scale))
        }
        let dir = art["dir"].str.isEmpty ? NSTemporaryDirectory() : art["dir"].str
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let id = core.detail["meta"]["id"].str.map { $0.isASCII && ($0.isLetter || $0.isNumber) ? $0 : "_" }
        let path = (dir as NSString).appendingPathComponent("\(String(id))-\(which)-\(Int(Date().timeIntervalSince1970)).jpg")
        guard let jpg = pic.jpegData(compressionQuality: 0.92), (try? jpg.write(to: URL(fileURLWithPath: path))) != nil else {
            error = T("Could not save the picture."); return
        }
        error = nil
        core.cmd(["cmd": "set_art", "which": which, "value": path])
    }
}

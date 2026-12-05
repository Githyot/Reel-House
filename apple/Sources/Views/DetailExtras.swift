import SwiftUI

/// The scores of the title with their links: IMDb (from the addon / OMDb) and MyAnimeList (score, rank, members).
struct ScoresRow: View {
    let d: JSON
    var body: some View {
        let meta = d["meta"], info = d["mal"]["info"]
        let imdb = meta["imdbId"].text ?? (meta["id"].str.hasPrefix("tt") ? meta["id"].str.split(separator: ":").first.map(String.init) : nil)
        if imdb != nil || info["score"].num > 0 {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: Grid.gutter) {
                    if let imdb, let u = URL(string: "https://www.imdb.com/title/\(imdb)/") {
                        Link(destination: u) {
                            chip(title: "IMDb", value: meta["rating"].text.map { "★ \($0)" } ?? T("Open"), color: .yellow)
                        }
                        if let r = URL(string: "https://www.imdb.com/title/\(imdb)/reviews/") {
                            Link(destination: r) { chip(title: "IMDb", value: T("Reviews"), color: .yellow) }
                        }
                    }
                    if info["score"].num > 0 {
                        let mal = info["url"].url
                        let rank = info["rank"].int > 0 ? "  #\(info["rank"].int)" : ""
                        Group {
                            if let mal { Link(destination: mal) { chip(title: "MAL", value: String(format: "★ %.2f", info["score"].num) + rank, color: .blue) } }
                            else { chip(title: "MAL", value: String(format: "★ %.2f", info["score"].num) + rank, color: .blue) }
                        }
                    }
                }
            }
            .scrollClipDisabled()
        }
    }

    private func chip(title: String, value: String, color: Color) -> some View {
        HStack(spacing: 6) {
            Text(title).font(.caption.weight(.heavy)).foregroundStyle(.black)
                .padding(.horizontal, 6).padding(.vertical, 2)
                .background(color, in: RoundedRectangle(cornerRadius: 4))
            Text(value).font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
        }
        .padding(.horizontal, 10)
        .frame(minHeight: Grid.touch)
        .background(Color(.secondarySystemFill), in: Capsule())
    }
}

/// The rest of the Qt title page under the episodes: the cast (characters and voice actors), similar titles and the
/// reviews from MyAnimeList or TMDB, with a link to all of them.
struct DetailExtras: View {
    let d: JSON
    @State private var opened: Set<Int> = []
    @State private var tag = ""
    private var core: Core { Core.shared }

    var body: some View {
        let mal = d["mal"]
        VStack(alignment: .leading, spacing: 24) {
            if mal["loading"].bool && mal["info"].isNull {
                HStack(spacing: 8) { ProgressView(); Text(T("Looking it up on MyAnimeList…")).font(.footnote).foregroundStyle(.secondary) }
            }
            cast(mal["characters"].arr)
            similar(mal["recs"].arr, tmdb: mal["source"].str == "tmdb")
            reviews(mal["reviews"].arr, url: mal["info"]["url"].url, tmdb: mal["source"].str == "tmdb")
        }
        .padding(.top, 8)
    }

    @ViewBuilder private func cast(_ list: [JSON]) -> some View {
        if !list.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                Text(T("Characters and cast")).font(.title3.weight(.bold))
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(alignment: .top, spacing: 12) {
                        ForEach(Array(list.enumerated()), id: \.offset) { _, c in
                            VStack(spacing: 4) {
                                RemoteImage(url: c["image"].url, placeholder: Color.gray.opacity(0.25))
                                    .frame(width: 76, height: 76).clipShape(Circle())
                                Text(c["name"].str).font(.caption.weight(.semibold)).lineLimit(2).multilineTextAlignment(.center)
                                if let a = c["actor"].text {
                                    Text(a).font(.caption2).foregroundStyle(.secondary).lineLimit(2).multilineTextAlignment(.center)
                                }
                            }
                            .frame(width: 92)
                        }
                    }
                }
                .scrollClipDisabled()
            }
        }
    }

    @ViewBuilder private func similar(_ list: [JSON], tmdb: Bool) -> some View {
        if !list.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                Text(T("Similar titles")).font(.title3.weight(.bold))
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(alignment: .top, spacing: Grid.gutter) {
                        ForEach(Array(list.enumerated()), id: \.offset) { _, c in
                            Button { core.cmd(["cmd": "open_card", "card": c.any]) } label: {
                                VStack(alignment: .leading, spacing: 4) {
                                    RemoteImage(url: c["image"].url, placeholder: Color.gray.opacity(0.25))
                                        .frame(width: 112, height: 168).clipShape(RoundedRectangle(cornerRadius: 10))
                                    Text(c["title"].str).font(.caption.weight(.semibold)).lineLimit(2)
                                    if c["score"].num > 0 {
                                        Text(String(format: "★ %.1f", c["score"].num)).font(.caption2).foregroundStyle(.secondary)
                                    }
                                }
                                .frame(width: 112, alignment: .leading)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .scrollClipDisabled()
            }
        }
    }

    @ViewBuilder private func reviews(_ all: [JSON], url: URL?, tmdb: Bool) -> some View {
        if !all.isEmpty {
            let list = tag.isEmpty ? all : all.filter { kind($0) == tag }
            VStack(alignment: .leading, spacing: 12) {
                Text(T("Reviews")).font(.title3.weight(.bold))
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        filter("", T("All"), .gray)
                        filter("rec", T("Recommended"), .green)
                        filter("mixed", T("Mixed feelings"), .orange)
                        filter("not", T("Not recommended"), .red)
                    }
                }
                .scrollClipDisabled()
                ForEach(Array(list.enumerated()), id: \.offset) { i, r in review(i, r) }
                if let url {
                    Link(tmdb ? T("All reviews on TMDB") : T("All reviews on MyAnimeList"), destination: url.appendingPathComponent("reviews"))
                        .font(.subheadline.weight(.semibold))
                        .frame(minHeight: Grid.touch)
                }
            }
        }
    }

    private func kind(_ r: JSON) -> String {
        let t = r["tag"].str.lowercased()
        return t.contains("not") ? "not" : t.contains("mixed") ? "mixed" : t.contains("recommend") ? "rec" : ""
    }

    private func filter(_ k: String, _ label: String, _ c: Color) -> some View {
        Button { tag = k } label: {
            Text(label).font(.caption.weight(.semibold)).padding(.horizontal, 12).frame(minHeight: Grid.touch)
                .background((tag == k ? c.opacity(0.35) : Color(.secondarySystemFill)), in: Capsule())
        }
        .buttonStyle(.plain)
    }

    private func review(_ i: Int, _ r: JSON) -> some View {
        let open = opened.contains(i)
        let color: Color = kind(r) == "rec" ? .green : kind(r) == "mixed" ? .orange : kind(r) == "not" ? .red : .gray
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                RemoteImage(url: r["avatar"].url, placeholder: Color.gray.opacity(0.25)).frame(width: 36, height: 36).clipShape(Circle())
                VStack(alignment: .leading, spacing: 2) {
                    Text(r["user"].str).font(.subheadline.weight(.semibold)).lineLimit(1)
                    Text(r["date"].str).font(.caption2).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                if let t = r["tag"].text {
                    Text(T(t)).font(.caption2.weight(.bold)).padding(.horizontal, 8).padding(.vertical, 3)
                        .background(color.opacity(0.3), in: Capsule())
                }
                if r["score"].int > 0 { Text("★ \(r["score"].int)").font(.caption.weight(.bold)) }
            }
            if r["spoiler"].bool && !open {
                Text(T("Contains spoilers. Tap to read.")).font(.footnote).foregroundStyle(.secondary).italic()
            } else {
                Text(r["text"].str).font(.footnote).lineLimit(open ? nil : 6).fixedSize(horizontal: false, vertical: true)
            }
            if r["reactions"].int > 0 {
                Label("\(r["reactions"].int)", systemImage: "hand.thumbsup").font(.caption2).foregroundStyle(.secondary)
            }
        }
        .padding(12)
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 14))
        .contentShape(Rectangle())
        .onTapGesture { withAnimation { if open { opened.remove(i) } else { opened.insert(i) } } }
    }
}

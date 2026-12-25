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
            if !mal["info"].isNull { MalCard(mal: mal) }
            // nothing came back from MyAnimeList (offline, slow): ask again (Qt: retry_mal)
            if !mal["loading"].bool && mal["info"].isNull && mal["characters"].arr.isEmpty {
                Button { core.cmd(["cmd": "retry_mal"]) } label: {
                    Label(T("Look it up on MyAnimeList again"), systemImage: "arrow.clockwise").frame(minHeight: Grid.touch)
                }
                .buttonStyle(.bordered)
            }
            cast(mal["characters"].arr)
            similar(mal["recs"].arr, tmdb: mal["source"].str == "tmdb")
            reviews(mal["reviews"].arr, url: mal["info"]["url"].url, tmdb: mal["source"].str == "tmdb")
            imdbReviews(mal)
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

    /// The user reviews of IMDb (Qt: the second ReviewsSection), loaded in the app; the link stays when IMDb sent none.
    @ViewBuilder private func imdbReviews(_ mal: JSON) -> some View {
        if let url = mal["imdbUrl"].url {
            let all = mal["imdbReviews"].arr
            VStack(alignment: .leading, spacing: 12) {
                Text(T("IMDb reviews")).font(.title3.weight(.bold))
                if all.isEmpty {
                    HStack(spacing: 8) {
                        if mal["imdbLoading"].bool { ProgressView() }
                        Text(mal["imdbLoading"].bool ? T("Loading the reviews from IMDb…") : T("IMDb sent no reviews here. Open them on the site."))
                            .font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                }
                // Indices from 1000 so opening one does not open a MyAnimeList / TMDB review too.
                ForEach(Array(all.enumerated()), id: \.offset) { i, r in review(1000 + i, r) }
                Link(T("All reviews on IMDb"), destination: url)
                    .font(.subheadline.weight(.semibold))
                    .frame(minHeight: Grid.touch)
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

    /// The text of a review with its pictures and GIFs in their places (the core cuts it into `pieces`, as for the Qt
    /// ReviewCard). Folded: the first paragraph and the first picture; open: everything.
    @ViewBuilder private func reviewBody(_ r: JSON, open: Bool) -> some View {
        let pieces = r["pieces"].arr
        if pieces.isEmpty {
            Text(r["text"].str).font(.footnote).lineLimit(open ? nil : 6).fixedSize(horizontal: false, vertical: true)
        } else {
            let firstText = pieces.firstIndex { $0["text"].text != nil }
            let firstPic = pieces.firstIndex { $0["image"].url != nil }
            ForEach(Array(pieces.enumerated()), id: \.offset) { k, p in
                if open || k == firstText || k == firstPic {
                    if let t = p["text"].text {
                        Text(t).font(.footnote).lineLimit(open ? nil : 6).fixedSize(horizontal: false, vertical: true)
                    } else if let u = p["image"].url {
                        ReviewPicture(url: u)
                    }
                }
            }
            if !open, pieces.count > 2 || (firstText.map { pieces[$0]["text"].str.count > 420 } ?? false) {
                Text(T("Read more")).font(.caption.weight(.semibold)).foregroundStyle(.tint)
            }
        }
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
                reviewBody(r, open: open)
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


/// The MyAnimeList part of the Qt Info page: your status, score and episodes on your list (when signed in), and the
/// facts of the title (rank, popularity, members, studios, aired) in a sheet.
private struct MalCard: View {
    let mal: JSON
    @State private var info = false
    private var core: Core { Core.shared }

    var body: some View {
        let i = mal["info"], my = mal["my"]
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("MyAnimeList").font(.title3.weight(.bold))
                Spacer()
                Button(T("Info")) { info = true }.font(.subheadline.weight(.semibold)).frame(minHeight: Grid.touch)
            }
            if mal["logged"].bool {
                let status = my["status"].str
                let score = my["score"].int, watched = my["watched"].int
                let total = i["episodes"].int
                Menu {
                    ForEach(mal["statuses"].arr, id: \.self) { st in
                        Button { core.cmd(["cmd": "set_my_status", "status": st["id"].str, "score": score, "watched": watched]) } label: {
                            if st["id"].str == status { Label(T(st["label"].str), systemImage: "checkmark") } else { Text(T(st["label"].str)) }
                        }
                    }
                    if !my.isNull {
                        Button(role: .destructive) { core.cmd(["cmd": "remove_my_status"]) } label: { Label(T("Remove from my list"), systemImage: "trash") }
                    }
                } label: {
                    row(T("Status"), mal["statuses"].arr.first { $0["id"].str == status }.map { T($0["label"].str) } ?? T("Add to my list"))
                }
                Menu {
                    ForEach((0...10).reversed(), id: \.self) { n in
                        Button(n == 0 ? T("No score") : "\(n)") { core.cmd(["cmd": "set_my_status", "status": status.isEmpty ? "watching" : status, "score": n, "watched": watched]) }
                    }
                } label: { row(T("My score"), score > 0 ? "★ \(score)" : "—") }
                Stepper(value: Binding(get: { watched }, set: { v in
                    core.cmd(["cmd": "set_my_status", "status": status.isEmpty ? "watching" : status, "score": score, "watched": max(0, total > 0 ? min(v, total) : v)])
                }), in: 0...max(total, 9999)) {
                    Text(T("Episodes watched") + ": \(watched)" + (total > 0 ? "/\(total)" : ""))
                }
                .frame(minHeight: Grid.touch)
            } else {
                Text(T("Sign in to MyAnimeList in Preferences to keep your list here.")).font(.footnote).foregroundStyle(.secondary)
            }
        }
        .padding(14)
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 16))
        .sheet(isPresented: $info) { MalInfoSheet(i: i, age: core.detail["meta"]["age"], cert: mal["cert"].str).glassSheet([.medium, .large]) }
    }

    private func row(_ k: String, _ v: String) -> some View {
        HStack {
            Text(k).foregroundStyle(.primary)
            Spacer()
            Text(v).foregroundStyle(.secondary)
            Image(systemName: "chevron.up.chevron.down").font(.caption).foregroundStyle(.secondary)
        }
        .frame(minHeight: Grid.touch)
        .contentShape(Rectangle())
    }
}

private struct MalInfoSheet: View {
    let i: JSON
    var age: JSON = .null
    var cert: String = ""
    /// "16 anos · R", "Livre (L)", else the text of the page
    private var ageText: String {
        guard let label = age["label"].text else { return i["rating"].text ?? cert }
        let band = label == "L" ? T("All ages") + " (L)" : label + " " + T("years")
        let raw = age["raw"].str
        return raw.isEmpty || raw == label ? band : band + "  ·  " + raw
    }
    var body: some View {
        NavigationStack {
            List {
                Section {
                    fact(T("Score"), i["score"].num > 0 ? String(format: "%.2f (%@)", i["score"].num, "\(i["scoredBy"].int)") : "")
                    fact(T("Rank"), i["rank"].int > 0 ? "#\(i["rank"].int)" : "")
                    fact(T("Popularity"), i["popularity"].int > 0 ? "#\(i["popularity"].int)" : "")
                    fact(T("Members"), i["members"].int > 0 ? "\(i["members"].int)" : "")
                    fact(T("Type"), i["kind"].str)
                    fact(T("Episodes"), i["episodes"].int > 0 ? "\(i["episodes"].int)" : "")
                    fact(T("Status"), i["status"].str)
                    fact(T("Aired"), i["aired"].str)
                    fact(T("Studios"), i["studios"].arr.map { $0["name"].str }.joined(separator: ", "))
                    fact(T("Source"), i["source"].str)
                    fact(T("Age rating"), ageText)
                }
                if let syn = i["synopsis"].text { Section(T("Synopsis")) { Text(syn).font(.footnote) } }
                if let bg = i["background"].text { Section(T("Background")) { Text(bg).font(.footnote) } }
                if let u = i["url"].url { Section { Link(T("Open on MyAnimeList"), destination: u) } }
            }
            .navigationTitle(i["title"].str)
            .navigationBarTitleDisplayMode(.inline)
        }
    }

    @ViewBuilder private func fact(_ k: String, _ v: String) -> some View {
        if !v.isEmpty { LabeledContent(k, value: v) }
    }
}

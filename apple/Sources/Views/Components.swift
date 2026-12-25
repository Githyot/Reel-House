import SwiftUI

/// Where a page can lead.
enum Route: Hashable {
    case detail(id: String)
    case genre(name: String, kind: String)
    case calendar
}

/// One title of a catalog (the core's item JSON: id, kind, name, poster, background, logo, rating, releaseInfo...).
struct Item: Identifiable, Hashable {
    let json: JSON
    var id: String { json["id"].str }
    var name: String { json["name"].str }
    var kind: String { json["kind"].str }
    var poster: URL? { json["poster"].url }
    var background: URL? { json["background"].url ?? json["poster"].url }
    var logo: URL? { json["logo"].url }

    static func == (a: Item, b: Item) -> Bool { a.json == b.json }
    func hash(into h: inout Hasher) { h.combine(id) }
}

extension Core {
    /// Opens a title page (the core loads its episodes, streams and ratings) and tells the page stack to show it.
    func openDetail(_ item: Item, path: Binding<[Route]>) {
        cmd(["cmd": "open_detail", "item": item.json.any])
        path.wrappedValue.append(.detail(id: item.id))
    }
}

/// The age rating the Brazilian way (ClassInd colours: L green, 10 blue, 12 yellow, 14 orange, 16 red, 18 black).
/// `age` is the core's rating JSON (age, label, raw, adult); nothing shows while it is null.
struct AgeBadge: View {
    let age: JSON
    var size: CGFloat = 24

    static func color(_ years: Int) -> Color {
        switch years {
        case 18...: return Color(red: 0.11, green: 0.09, blue: 0.08)
        case 16...: return Color(red: 0.86, green: 0.16, blue: 0.15)
        case 14...: return Color(red: 0.90, green: 0.47, blue: 0.14)
        case 12...: return Color(red: 0.95, green: 0.72, blue: 0.02)
        case 10...: return Color(red: 0.06, green: 0.49, blue: 0.76)
        default: return Color(red: 0.05, green: 0.58, blue: 0.28)
        }
    }

    var body: some View {
        if !age.isNull, let label = age["label"].text {
            let years = age["age"].int
            let shape = RoundedRectangle(cornerRadius: size / 5, style: .continuous)
            Text(label)
                .font(.system(size: size * (label.count > 1 ? 0.5 : 0.58), weight: .heavy, design: .rounded))
                .foregroundStyle(years == 12 ? Color(red: 0.11, green: 0.09, blue: 0.08) : Color.white)
                .frame(width: size, height: size)
                .background(AgeBadge.color(years), in: shape)
                .overlay { if years >= 18 { shape.stroke(Color.white.opacity(0.55), lineWidth: 1) } }
                .accessibilityLabel(T("Age rating") + " " + label)
        }
    }
}

/// A poster with its name under it: 2:3, rounded, the name on two lines at most (rows stay aligned).
struct PosterCard: View {
    let item: Item
    var width: CGFloat = Grid.posterWidth
    var progress: Double? = nil
    var caption: String? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ZStack(alignment: .bottomLeading) {
                RemoteImage(url: item.poster)
                    .frame(width: width, height: width * Grid.posterRatio)
                    .clipShape(RoundedRectangle(cornerRadius: Grid.cardRadius, style: .continuous))
                if item.json["isNew"].bool {
                    Text(T("New"))
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 8).padding(.vertical, 4)
                        .background(Color.accentColor, in: Capsule())
                        .padding(8)
                        .frame(maxHeight: .infinity, alignment: .top)
                }
                if let progress, progress > 0 {
                    GeometryReader { g in
                        Capsule().fill(.white.opacity(0.35)).frame(height: 4)
                            .overlay(alignment: .leading) { Capsule().fill(Color.accentColor).frame(width: g.size.width * min(1, progress), height: 4) }
                    }
                    .frame(height: 4)
                    .padding(8)
                }
            }
            .frame(width: width, height: width * Grid.posterRatio)
            // 18 (adult content): the Brazilian rating square in the top right corner of the cover
            .overlay(alignment: .topTrailing) {
                if item.json["age"]["adult"].bool { AgeBadge(age: item.json["age"], size: 22).padding(8) }
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(item.name)
                    .font(.footnote.weight(.semibold))
                    .lineLimit(2)
                    .minimumScaleFactor(0.8)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                if let caption, !caption.isEmpty {
                    Text(caption).font(.caption2).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.8)
                }
            }
            .frame(width: width, height: 40, alignment: .topLeading)
        }
        .frame(width: width)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
    }
}

/// A titled row of posters that scrolls sideways, snapping to the posters, inside the page margins.
struct PosterRow: View {
    let title: String
    let items: [Item]
    @Binding var path: [Route]
    var progress: [String: Double] = [:]
    var onTap: ((Item, Int) -> Void)? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title)
                .font(.title3.weight(.bold))
                .lineLimit(2)
                .minimumScaleFactor(0.8)
                .fixedSize(horizontal: false, vertical: true)
                .pageMargins()
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: Grid.gutter + 4) {
                    ForEach(Array(items.enumerated()), id: \.element.id) { i, it in
                        Button {
                            if let onTap { onTap(it, i) } else { Core.shared.openDetail(it, path: $path) }
                        } label: {
                            PosterCard(item: it, progress: progress[it.id])
                        }
                        .buttonStyle(PressableStyle())
                    }
                }
                .scrollTargetLayout()
            }
            .contentMargins(.horizontal, Grid.margin, for: .scrollContent)
            .scrollTargetBehavior(.viewAligned)
        }
    }
}

/// A soft press: the card shrinks a little while held.
struct PressableStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.96 : 1)
            .opacity(configuration.isPressed ? 0.85 : 1)
            .animation(.spring(duration: 0.25), value: configuration.isPressed)
    }
}

/// The big pill buttons (Play, Continue): full width inside the margins, 50 pt tall, in the thumb zone.
struct PrimaryButton: View {
    let title: String
    var systemImage: String = "play.fill"
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            Label(title, systemImage: systemImage)
                .font(.headline)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .frame(maxWidth: .infinity, minHeight: 50)
        }
        .modifier(ProminentGlass())
    }
}

struct ProminentGlass: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content.buttonStyle(.glassProminent).buttonBorderShape(.capsule)
        } else {
            content.buttonStyle(.borderedProminent).buttonBorderShape(.capsule)
        }
    }
}

struct PlainGlass: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content.buttonStyle(.glass).buttonBorderShape(.capsule)
        } else {
            content.buttonStyle(.bordered).buttonBorderShape(.capsule)
        }
    }
}

/// A round icon button (44 pt, the smallest touch target of the grid).
struct RoundButton: View {
    let systemImage: String
    let label: String
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 17, weight: .semibold))
                .frame(width: Grid.touch, height: Grid.touch)
        }
        .modifier(PlainGlass())
        .buttonBorderShape(.circle)
        .accessibilityLabel(label)
    }
}

/// While the core is still loading and there is nothing yet.
struct LoadingPlaceholder: View {
    var text: String
    var body: some View {
        VStack(spacing: 12) {
            ProgressView()
            Text(text).font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity, minHeight: 240)
        .pageMargins()
    }
}

/// Seconds as 1:02:03 / 4:05.
func clock(_ s: Double) -> String {
    guard s.isFinite, s >= 0 else { return "0:00" }
    let t = Int(s)
    let h = t / 3600, m = (t % 3600) / 60, sec = t % 60
    return h > 0 ? String(format: "%d:%02d:%02d", h, m, sec) : String(format: "%d:%02d", m, sec)
}

func pad2(_ n: Int) -> String { String(format: "%02d", n) }

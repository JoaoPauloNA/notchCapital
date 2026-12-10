import SwiftUI

/// Menu retrátil de playlists: abre abaixo do player pelo botão de lista.
/// Troca de playlist no topo, busca por título/artista, clique toca no Spotify.
struct PlaylistDrawer: View {
    @ObservedObject var api = SpotifyAPI.shared
    @ObservedObject var np: NowPlaying
    @ObservedObject var settings = Settings.shared // troca de idioma ao vivo
    @State private var query = ""

    static let height: CGFloat = 300

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 22, style: .continuous)
        VStack(alignment: .leading, spacing: 10) {
            if np.track?.source == .music {
                note(tr("Por enquanto as playlists são só do Spotify.", "Playlists are Spotify-only for now."))
            } else if !api.isSignedIn {
                signedOut
            } else {
                header
                list
            }
        }
        .padding(16)
        .frame(width: BarView.width, height: Self.height, alignment: .topLeading)
        .clipShape(shape)
        .modifier(Glass(shape: shape, dim: 0, base: true))
        .onAppear { api.loadIfNeeded() }
    }

    private var signedOut: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(tr("Suas playlists", "Your playlists")).font(.system(size: 22, weight: .semibold, design: .serif))
            Text(tr("Entre uma vez no Spotify pelo navegador para ver e buscar suas playlists aqui.",
                    "Sign in to Spotify once in the browser to see and search your playlists here."))
                .font(.system(size: 12)).foregroundStyle(.white.opacity(0.7))
            HStack(spacing: 8) {
                Button(api.signingIn ? tr("Aguardando o navegador…", "Waiting for the browser…") : tr("Entrar no Spotify", "Sign in to Spotify")) {
                    api.signIn()
                }.buttonStyle(CapsuleGlassStyle()).disabled(api.signingIn)
                Button(tr("Configurações", "Settings")) { SettingsController.shared.show() }.buttonStyle(CapsuleGlassStyle())
            }.font(.system(size: 12, weight: .semibold))
            if let e = api.errorText { Text(e).font(.system(size: 11)).foregroundStyle(.orange).lineLimit(3) }
        }
    }

    private var header: some View {
        HStack(spacing: 8) {
            Menu {
                ForEach(api.playlists) { p in
                    Button(p.id == likedPlaylist.id ? tr("Músicas Curtidas", "Liked Songs") : p.name) {
                        query = ""
                        Task { await api.choose(p) }
                    }
                }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "music.note.list").font(.system(size: 11, weight: .semibold))
                    Text(api.selected.map { $0.id == likedPlaylist.id ? tr("Músicas Curtidas", "Liked Songs") : $0.name }
                         ?? tr("Escolha a playlist", "Choose a playlist"))
                        .font(.system(size: 12, weight: .semibold)).lineLimit(1)
                    Image(systemName: "chevron.up.chevron.down").font(.system(size: 9, weight: .bold)).opacity(0.7)
                }
                .padding(.horizontal, 12).frame(height: 30)
                .modifier(Glass(shape: Capsule(), dim: 0))
            }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").font(.system(size: 11, weight: .semibold)).opacity(0.7)
                TextField(tr("Buscar música ou artista", "Search song or artist"), text: $query)
                    .textFieldStyle(.plain).font(.system(size: 12))
                if !query.isEmpty {
                    Button { query = "" } label: { Image(systemName: "xmark.circle.fill").opacity(0.6) }.buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 12).frame(height: 30)
            .modifier(Glass(shape: Capsule(), dim: 0))
            .padding(.trailing, 2)
        }
    }

    private var filtered: [SPTrack] {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        guard !q.isEmpty else { return api.tracks }
        return api.tracks.filter { $0.name.lowercased().contains(q) || $0.artistText.lowercased().contains(q) }
    }

    @ViewBuilder private var list: some View {
        if let e = api.errorText {
            note(e)
        } else if api.loading && api.tracks.isEmpty {
            note(tr("Carregando…", "Loading…"))
        } else if filtered.isEmpty {
            note(query.isEmpty ? tr("Playlist vazia.", "Empty playlist.") : tr("Nada encontrado.", "Nothing found."))
        } else {
            ScrollView(.vertical, showsIndicators: false) {
                LazyVStack(alignment: .leading, spacing: 1) {
                    ForEach(Array(filtered.enumerated()), id: \.offset) { i, t in row(i, t) }
                }
            }
        }
    }

    private func row(_ i: Int, _ t: SPTrack) -> some View {
        let playing = np.track?.title == t.name
        return Button {
            let ctx = (api.selected?.uri.isEmpty == false) ? api.selected?.uri : nil
            np.playSpotify(track: t.uri, context: ctx)
        } label: {
            HStack(spacing: 10) {
                Group {
                    if playing { Image(systemName: "waveform").foregroundStyle(.green) }
                    else { Text("\(i + 1)").foregroundStyle(.white.opacity(0.45)) }
                }
                .font(.system(size: 10.5, weight: .semibold).monospacedDigit()).frame(width: 24, alignment: .trailing)
                VStack(alignment: .leading, spacing: 1) {
                    Text(t.name).font(.system(size: 12.5, weight: playing ? .bold : .regular)).lineLimit(1)
                        .foregroundStyle(playing ? Color.green : .white)
                    Text(t.artistText).font(.system(size: 10.5)).foregroundStyle(.white.opacity(0.55)).lineLimit(1)
                }
                Spacer(minLength: 6)
                Text(ProgressRow.fmt(Double(t.duration_ms) / 1000))
                    .font(.system(size: 10.5).monospacedDigit()).foregroundStyle(.white.opacity(0.45))
            }
            .padding(.horizontal, 8).padding(.vertical, 5)
            .background(.white.opacity(playing ? 0.08 : 0), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func note(_ s: String) -> some View {
        Text(s).font(.system(size: 12)).foregroundStyle(.white.opacity(0.75))
            .padding(12).frame(maxWidth: .infinity, alignment: .leading)
            .background(.white.opacity(0.065), in: RoundedRectangle(cornerRadius: 15, style: .continuous))
    }
}

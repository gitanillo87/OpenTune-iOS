import SwiftUI

struct SearchView: View {
    @State private var query = ""
    @State private var filter: SearchFilter = .all
    @State private var page: Page?
    @State private var suggestions: [String] = []
    @State private var isLoading = false
    @State private var error: String?
    @State private var submitted = false

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 16) {
                filterBar

                if let error {
                    ErrorBanner(message: error) { Task { await search() } }
                }

                if isLoading {
                    ProgressView()
                        .frame(maxWidth: .infinity)
                        .padding(.top, 30)
                }

                if !submitted, !suggestions.isEmpty {
                    suggestionList
                } else if let page {
                    if page.shelves.isEmpty {
                        EmptyState(symbol: "magnifyingglass",
                                   title: "Sin resultados",
                                   message: "Prueba con otra forma de escribirlo o con otro filtro.")
                    } else {
                        ForEach(page.shelves) { shelf in
                            ShelfView(shelf: shelf)
                        }
                    }
                } else if !isLoading, submitted {
                    EmptyState(symbol: "magnifyingglass", title: "No se encontró nada")
                } else if !isLoading {
                    EmptyState(symbol: "music.note.list",
                               title: "Busca algo para escuchar",
                               message: "Busca en el catálogo de YouTube Music por canción, álbum, artista o lista.")
                }
            }
            .padding(.vertical, 8)
        }
        .navigationTitle("Buscar")
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always),
                    prompt: "Canciones, álbumes, artistas")
        .textInputAutocapitalization(.never)
        .autocorrectionDisabled()
        .onSubmit(of: .search) { Task { await search() } }
        .onChange(of: query) { _ in submitted = false }
        .onChange(of: filter) { _ in
            if submitted { Task { await search() } }
        }
        .task(id: query) { await loadSuggestions() }
    }

    private var filterBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(SearchFilter.allCases) { item in
                    Button {
                        filter = item
                    } label: {
                        Text(item.label)
                            .font(.subheadline.weight(.semibold))
                            .padding(.horizontal, 14)
                            .padding(.vertical, 7)
                            .background(
                                Capsule().fill(filter == item
                                               ? AnyShapeStyle(Color.accentColor)
                                               : AnyShapeStyle(Color.white.opacity(0.09)))
                            )
                            .foregroundStyle(filter == item ? .black : .primary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 16)
        }
    }

    private var suggestionList: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(suggestions.enumerated()), id: \.offset) { _, suggestion in
                Button {
                    query = suggestion
                    submitted = true
                    Task { await search() }
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: "magnifyingglass")
                            .foregroundStyle(.secondary)
                        Text(suggestion)
                            .lineLimit(1)
                        Spacer()
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }

    @MainActor
    private func loadSuggestions() async {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !submitted else {
            if trimmed.isEmpty { suggestions = [] }
            return
        }
        try? await Task.sleep(nanoseconds: 250_000_000)
        guard !Task.isCancelled, query.trimmingCharacters(in: .whitespacesAndNewlines) == trimmed else { return }
        suggestions = (try? await InnerTube.shared.suggestions(for: trimmed)) ?? []
    }

    @MainActor
    private func search() async {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            page = nil
            submitted = false
            return
        }
        submitted = true
        suggestions = []
        isLoading = true
        error = nil
        do {
            page = try await InnerTube.shared.search(trimmed, filter: filter)
        } catch {
            self.error = error.localizedDescription
            page = nil
        }
        isLoading = false
    }
}

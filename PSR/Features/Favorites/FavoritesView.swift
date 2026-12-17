import SwiftUI

struct FavoritesView: View {
    @Environment(AppModel.self) private var model
    @State private var newListName = ""
    @State private var showNewList = false
    @State private var editingList: ChannelList? = nil
    @State private var showLocationPicker = false

    var body: some View {
        NavigationStack {
            List {
                Section("Favorite scanner feeds") {
                    let favs = model.library.favoriteFeeds
                    if favs.isEmpty {
                        Text("Tap ☆ on any feed to add it here.").foregroundStyle(PSRTheme.textSecondary).listRowBackground(PSRTheme.panel)
                    }
                    ForEach(groupedFavorites, id: \.0) { group in
                        Text(group.0.title.uppercased()).font(.caption2.weight(.heavy)).foregroundStyle(PSRTheme.textSecondary)
                            .listRowBackground(Color.clear)
                        ForEach(group.1) { feed in
                            FeedRow(feed: feed, queue: favs).listRowBackground(PSRTheme.panel)
                        }
                    }
                }

                Section("Favorite repeaters") {
                    if model.library.favoriteRepeaters.isEmpty {
                        Text("Star repeaters in Ham Radio to keep them here (available offline).")
                            .foregroundStyle(PSRTheme.textSecondary).listRowBackground(PSRTheme.panel)
                    }
                    ForEach(model.library.favoriteRepeaters) { r in
                        NavigationLink(value: r) {
                            RepeaterRow(repeater: r, distance: model.monitoredPoint.flatMap { c in r.point.map { c.distance(to: $0) } })
                        }
                        .listRowBackground(PSRTheme.panel)
                    }
                    .onDelete { model.library.favoriteRepeaters.remove(atOffsets: $0) }
                    .onMove { model.library.favoriteRepeaters.move(fromOffsets: $0, toOffset: $1) }
                }

                Section {
                    ForEach(model.library.channelLists) { list in
                            HStack {
                                Image(systemName: "list.bullet.rectangle").foregroundStyle(PSRTheme.signal)
                                VStack(alignment: .leading) {
                                    Text(list.name).foregroundStyle(.white)
                                    Text("\(list.feedIDs.count) feeds · \(list.repeaterIDs.count) repeaters")
                                        .font(.caption).foregroundStyle(PSRTheme.textSecondary)
                                }
                                Spacer()
                                let feeds = list.feedIDs.compactMap { model.library.feed(id: $0) }
                                if let first = feeds.first {
                                    Button { model.play(first, from: feeds) } label: {
                                        Image(systemName: "play.circle.fill").font(.title2).foregroundStyle(PSRTheme.signal)
                                    }
                                    .buttonStyle(.borderless)
                                    .accessibilityLabel("Play \(list.name)")
                                }
                                Button { editingList = list } label: {
                                    Image(systemName: "pencil.circle").font(.title2).foregroundStyle(PSRTheme.textSecondary)
                                }
                                .buttonStyle(.borderless)
                                .accessibilityLabel("Edit \(list.name)")
                            }
                        .listRowBackground(PSRTheme.panel)
                    }
                    .onDelete { model.library.channelLists.remove(atOffsets: $0) }
                    Button { showNewList = true } label: { Label("New channel list", systemImage: "plus") }
                        .listRowBackground(PSRTheme.panel)
                } header: {
                    Text("Custom channel lists")
                } footer: {
                    Text("Playing a list makes its feeds the quick-switch queue (next/previous, lock screen).")
                }

                Section("Saved locations") {
                    ForEach(model.library.savedLocations) { loc in
                        Button {
                            model.library.activeLocationID = loc.id
                        } label: {
                            HStack {
                                Image(systemName: model.library.activeLocationID == loc.id ? "checkmark.circle.fill" : "mappin.circle")
                                    .foregroundStyle(PSRTheme.signal)
                                Text(loc.name).foregroundStyle(.white)
                            }
                        }
                        .listRowBackground(PSRTheme.panel)
                    }
                    .onDelete { idx in
                        let removed = idx.map { model.library.savedLocations[$0].id }
                        model.library.savedLocations.remove(atOffsets: idx)
                        if let a = model.library.activeLocationID, removed.contains(a) { model.library.activeLocationID = nil }
                    }
                    Button { showLocationPicker = true } label: { Label("Add or choose location", systemImage: "plus") }
                        .listRowBackground(PSRTheme.panel)
                }
            }
            .listStyle(.insetGrouped)
            .psrScreen()
            .navigationTitle("Favorites")
            .navigationDestination(for: Repeater.self) { RepeaterDetailView(repeater: $0) }
            .toolbar { EditButton() }
            .alert("New channel list", isPresented: $showNewList) {
                TextField("Name", text: $newListName)
                Button("Create") {
                    let name = newListName.trimmingCharacters(in: .whitespaces)
                    if !name.isEmpty { model.library.channelLists.append(ChannelList(name: name)) }
                    newListName = ""
                }
                Button("Cancel", role: .cancel) { newListName = "" }
            }
            .sheet(item: $editingList) { ChannelListEditor(listID: $0.id) }
            .sheet(isPresented: $showLocationPicker) { LocationPickerView() }
        }
    }

    private var groupedFavorites: [(FeedCategory, [AudioFeed])] {
        let favs = model.library.favoriteFeeds
        return FeedCategory.allCases.compactMap { c in
            let items = favs.filter { $0.category == c }
            return items.isEmpty ? nil : (c, items)
        }
    }
}

struct ChannelListEditor: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let listID: UUID

    private var index: Int? { model.library.channelLists.firstIndex { $0.id == listID } }

    var body: some View {
        NavigationStack {
            List {
                if let i = index {
                    Section("Name") {
                        TextField("List name", text: Binding(
                            get: { model.library.channelLists[i].name },
                            set: { model.library.channelLists[i].name = $0 }))
                    }
                    Section("Scanner feeds") {
                        if model.library.feeds.isEmpty {
                            Text("Add feeds in the Scanner tab first.").foregroundStyle(PSRTheme.textSecondary)
                        }
                        ForEach(model.library.feeds) { feed in
                            let on = model.library.channelLists[i].feedIDs.contains(feed.id)
                            Button {
                                if on { model.library.channelLists[i].feedIDs.removeAll { $0 == feed.id } }
                                else { model.library.channelLists[i].feedIDs.append(feed.id) }
                            } label: {
                                HStack {
                                    Image(systemName: on ? "checkmark.circle.fill" : "circle").foregroundStyle(PSRTheme.signal)
                                    Image(systemName: feed.category.systemImage).foregroundStyle(PSRTheme.textSecondary)
                                    Text(feed.name).foregroundStyle(.white)
                                }
                            }
                        }
                    }
                    Section("Repeaters (from favorites)") {
                        if model.library.favoriteRepeaters.isEmpty {
                            Text("Star repeaters to add them to lists.").foregroundStyle(PSRTheme.textSecondary)
                        }
                        ForEach(model.library.favoriteRepeaters) { r in
                            let on = model.library.channelLists[i].repeaterIDs.contains(r.id)
                            Button {
                                if on { model.library.channelLists[i].repeaterIDs.removeAll { $0 == r.id } }
                                else { model.library.channelLists[i].repeaterIDs.append(r.id) }
                            } label: {
                                HStack {
                                    Image(systemName: on ? "checkmark.circle.fill" : "circle").foregroundStyle(PSRTheme.signal)
                                    Text("\(r.callsign) \(Fmt.mhz(r.outputMHz))").font(.body.monospaced()).foregroundStyle(.white)
                                }
                            }
                        }
                    }
                } else {
                    Text("This list was deleted.")
                }
            }
            .psrScreen()
            .navigationTitle("Edit List")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
    }
}

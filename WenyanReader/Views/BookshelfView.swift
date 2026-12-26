import SwiftUI

struct BookshelfView: View {
    @EnvironmentObject var store: LibraryStore
    @State private var showAdd = false

    private let columns = [GridItem(.adaptive(minimum: 104), spacing: 16)]

    var body: some View {
        NavigationView {
            VStack(spacing: 0) {
                if !store.status.isEmpty || store.bootstrapping {
                    HStack(spacing: 8) {
                        if store.bootstrapping { ProgressView().scaleEffect(0.8) }
                        Text(store.status).font(.caption).foregroundColor(.secondary).lineLimit(2)
                        Spacer()
                    }.padding(.horizontal).padding(.vertical, 6)
                }
                if store.books.isEmpty {
                    Spacer()
                    VStack(spacing: 12) {
                        Image(systemName: "books.vertical").font(.system(size: 48)).foregroundColor(.secondary)
                        Text("书架还是空的").font(.headline)
                        Text("点右上角 + 输入书名直搜加书，或导入本地 TXT / EPUB").font(.caption)
                            .foregroundColor(.secondary).multilineTextAlignment(.center)
                        Button("添加第一本书") { showAdd = true }.buttonStyle(.borderedProminent)
                    }.padding()
                    Spacer()
                } else {
                    ScrollView {
                        LazyVGrid(columns: columns, spacing: 18) {
                            ForEach(store.books) { book in
                                NavigationLink(destination: ReaderView(book: book)) {
                                    BookCell(book: book)
                                }.buttonStyle(.plain)
                                .contextMenu {
                                    Button(role: .destructive) { store.removeBook(book.id) } label: {
                                        Label("移出书架", systemImage: "trash")
                                    }
                                }
                            }
                        }.padding()
                    }
                }
            }
            .navigationTitle("文言阅 · 书架")
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button { showAdd = true } label: { Image(systemName: "plus") }
                }
                ToolbarItem(placement: .navigationBarLeading) {
                    Text("\(store.books.count) 本 · \(store.sources.filter { $0.enabled }.count) 源")
                        .font(.caption).foregroundColor(.secondary)
                }
            }
            .sheet(isPresented: $showAdd) { AddBookView() }
        }
    }
}

private struct BookCell: View {
    let book: Book
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ZStack(alignment: .bottomLeading) {
                RoundedRectangle(cornerRadius: 8)
                    .fill(LinearGradient(colors: [Color(hex: "8C6E54"), Color(hex: "C8A97E")],
                                         startPoint: .topLeading, endPoint: .bottomTrailing))
                    .frame(height: 132)
                VStack(alignment: .leading, spacing: 3) {
                    Text(book.title).font(.headline).foregroundColor(.white).lineLimit(2)
                    Text(book.author.isEmpty ? book.origin : book.author).font(.caption2).foregroundColor(.white.opacity(0.85)).lineLimit(1)
                }.padding(8)
            }
            HStack(spacing: 4) {
                if book.translationEnabled { Label("译文", systemImage: "character.book.closed").font(.caption2).foregroundColor(.accentColor) }
                Spacer()
                Text("第\(book.lastChapter + 1)章").font(.caption2).foregroundColor(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

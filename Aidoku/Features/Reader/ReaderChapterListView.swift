//
//  ReaderChapterListView.swift
//  Aidoku (iOS)
//
//  Created by Skitty on 12/20/22.
//

import SwiftUI
import AidokuRunner

struct ReaderChapterListView: View {
    var chapterList: [AidokuRunner.Chapter]
    @State var chapter: AidokuRunner.Chapter
    var manga: MangaIdentifier?
    var chapterSet: ((AidokuRunner.Chapter) -> Void)?

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        PlatformNavigationStack {
            ScrollViewReader { proxy in
                List(chapterList) { chapter in
                    Button {
                        self.chapter = chapter
                        chapterSet?(chapter)
                    } label: {
                        HStack {
                            VStack(alignment: .leading) {
                                Text(displayString(for: chapter))
                                    .foregroundColor(.primary)
                                    .font(.subheadline)
                                if let title = chapter.title, chapter.chapterNumber != nil || chapter.volumeNumber != nil {
                                    Text(title)
                                        .foregroundColor(.secondary)
                                        .font(.subheadline)
                                }
                            }
                            Spacer()
                            if let id = identifier(chapter) { ChapterBookmarkBadge(id: id) }
                            if chapter == self.chapter {
                                Image(systemName: "checkmark")
                                    .foregroundColor(.accentColor)
                            }
                        }
                        .padding(.vertical, 2)
                    }
                    .swipeActions(edge: .leading) {
                        if let id = identifier(chapter) {
                            Button { ChapterBookmarks.shared.toggle(id) } label: { Label("Marque-page", systemImage: "bookmark") }
                                .tint(.accentColor)
                        }
                    }
                    .contextMenu { if let id = identifier(chapter) { ChapterBookmarkButton(id: id) } }
                    .id(chapter.id)
                }
                .onAppear {
                    proxy.scrollTo(chapter.id, anchor: .center)
                }
            }
            .navigationTitle(NSLocalizedString("CHAPTERS"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    CloseButton {
                        dismiss()
                    }
                }
            }
        }
    }

    private func identifier(_ chapter: AidokuRunner.Chapter) -> ChapterIdentifier? {
        manga.map { .init(sourceKey: $0.sourceKey, mangaKey: $0.mangaKey, chapterKey: chapter.key) }
    }

    private func displayString(for chapter: AidokuRunner.Chapter) -> String {
        if let chapterNum = chapter.chapterNumber {
            if let volumeNum = chapter.volumeNumber {
                String(
                    format: NSLocalizedString("VOL_X") + " " + NSLocalizedString("CH_X"),
                    volumeNum,
                    chapterNum
                )
            } else {
                String(format: NSLocalizedString("CHAPTER_X"), chapterNum)
            }
        } else if let volumeNum = chapter.volumeNumber {
            String(format: NSLocalizedString("VOLUME_X"), volumeNum)
        } else {
            chapter.title ?? ""
        }
    }
}

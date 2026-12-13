import SwiftUI

struct LanguagePicker: View {
    @ObservedObject var studio: Studio

    var body: some View {
        Menu {
            ForEach(InterfaceLanguage.allCases, id: \.self) { language in
                Button {
                    studio.onSelectLanguage?(language)
                } label: {
                    if language == InterfaceLanguage.current {
                        Label(language.title, systemImage: "checkmark")
                    } else { Text(language.title) }
                }
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "globe")
                Text(L("EN", "中文"))
            }.fixedSize()
        }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        .help(L("Language", "语言")).accessibilityLabel(L("Language", "语言"))
    }
}

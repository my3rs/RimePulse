import SwiftUI
import RimePulseCore

/// 单条词条编辑弹窗
struct EditWordSheet: View {
    @Environment(\.dismiss) private var dismiss

    let entry: WordEntry
    let onSave: (WordEntry) -> Void

    @State private var word: String
    @State private var code: String
    @State private var priority: String
    @State private var note: String

    init(entry: WordEntry, onSave: @escaping (WordEntry) -> Void) {
        self.entry = entry
        self.onSave = onSave
        _word = State(initialValue: entry.word)
        _code = State(initialValue: entry.code)
        _priority = State(initialValue: entry.priority)
        _note = State(initialValue: entry.note)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("编辑词条")
                .font(.headline)

            Form {
                TextField("词条", text: $word)
                TextField("编码", text: $code)
                TextField("权重", text: $priority)
                TextField("备注", text: $note)
            }
            .formStyle(.grouped)

            HStack {
                Spacer()
                Button("取消") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("保存修改") {
                    let updated = WordEntry(
                        id: entry.id,
                        word: word.trimmingCharacters(in: .whitespacesAndNewlines),
                        code: code.trimmingCharacters(in: .whitespacesAndNewlines),
                        priority: priority.trimmingCharacters(in: .whitespacesAndNewlines),
                        note: note.trimmingCharacters(in: .whitespacesAndNewlines)
                    )
                    onSave(updated)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(
                    word.trimmingCharacters(in: .whitespaces).isEmpty
                        || code.trimmingCharacters(in: .whitespaces).isEmpty
                )
            }
        }
        .padding(20)
        .frame(width: 380)
    }
}

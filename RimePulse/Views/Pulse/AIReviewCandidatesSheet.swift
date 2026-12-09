import RimePulseCore
import SwiftUI

/// AI 筛选去噪结果预览确认弹窗：默认勾选 AI 判定的噪音碎片，由用户确认后批量忽略
struct AIReviewCandidatesSheet: View {
    @Environment(\.dismiss) private var dismiss

    let reviews: [AICandidateReview]
    let onConfirmIgnore: (Set<String>) -> Void

    @State private var selectedToIgnore: Set<String>

    init(
        reviews: [AICandidateReview],
        onConfirmIgnore: @escaping (Set<String>) -> Void
    ) {
        self.reviews = reviews
        self.onConfirmIgnore = onConfirmIgnore
        _selectedToIgnore = State(
            initialValue: Set(reviews.filter { !$0.keep }.map(\.word))
        )
    }

    private var noiseItems: [AICandidateReview] {
        reviews.filter { !$0.keep }
    }

    private var keepItems: [AICandidateReview] {
        reviews.filter(\.keep)
    }

    var body: some View {
        VStack(spacing: 0) {
            // 顶部摘要
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("AI 筛选去噪结果")
                        .font(.headline)
                    Text("建议保留 \(keepItems.count) 条 · 建议忽略 \(noiseItems.count) 条")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)

            Divider()

            // 评审明细列表
            List {
                if !noiseItems.isEmpty {
                    Section("建议忽略（勾选后将移出候选榜）") {
                        ForEach(noiseItems) { item in
                            reviewRow(item)
                        }
                    }
                }

                if !keepItems.isEmpty {
                    Section("建议保留") {
                        ForEach(keepItems) { item in
                            reviewRow(item)
                        }
                    }
                }
            }
            .listStyle(.inset(alternatesRowBackgrounds: true))
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            Divider()

            // 底部操作栏
            HStack {
                Text("已选中 \(selectedToIgnore.count) 条待忽略")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                Spacer()

                Button("取消") {
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)

                Button("忽略选中（\(selectedToIgnore.count)）", role: .destructive) {
                    onConfirmIgnore(selectedToIgnore)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(selectedToIgnore.isEmpty)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
        }
        .frame(width: 500, height: 420)
    }

    private func reviewRow(_ item: AICandidateReview) -> some View {
        let isChecked = Binding<Bool>(
            get: { selectedToIgnore.contains(item.word) },
            set: { checked in
                if checked {
                    selectedToIgnore.insert(item.word)
                } else {
                    selectedToIgnore.remove(item.word)
                }
            }
        )

        return HStack(spacing: 10) {
            Toggle("", isOn: isChecked)
                .toggleStyle(.checkbox)
                .labelsHidden()

            Text(item.word)
                .font(.body)
                .strikethrough(selectedToIgnore.contains(item.word), color: .secondary)

            Spacer()

            Text(item.reason)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .padding(.vertical, 2)
    }
}

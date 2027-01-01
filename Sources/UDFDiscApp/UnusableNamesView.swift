// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI
import UDFKit

/// What to do with names that Windows can't use.
enum NameChoice { case fix, keep, cancel }

/// Asked once, before anything is written, for everything being added.
struct UnusableNamesView: View {
    @EnvironmentObject private var model: AppModel
    let names: [UnusableName]

    /// Those can't be kept.
    private var someTooLong: Bool { names.contains { $0.problem == .tooLong } }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(names.count == 1 ? L("有 1 个名字在 Windows 上不能用", "1 Name Doesn't Work on Windows")
                                  : L("有 \(names.count) 个名字在 Windows 上不能用", "\(names.count) Names Don't Work on Windows"))
                .font(.headline)
            Text(L("光盘拿到 Windows 上，这些项目可能显示成别的名字，或者打不开。可以在添加时改成右边的名字，Mac 上的原文件不变。",
                   "On Windows these items may show up under another name or fail to open. They can be renamed as shown here when they are added. The originals on this Mac don't change."))
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(names) { item in
                        HStack(spacing: 8) {
                            name(item.name).foregroundStyle(.secondary)
                            Image(systemName: "arrow.right").font(.caption).foregroundStyle(.tertiary)
                                .accessibilityLabel(L("改成", "becomes"))
                            name(item.suggestion)
                        }
                        .padding(.horizontal, 10)
                        .frame(height: Self.row)
                        .help("\((item.source.path as NSString).abbreviatingWithTildeInPath)\n\(item.problem.explanation)")
                    }
                }
            }
            .frame(height: min(CGFloat(names.count), 6.5) * Self.row)
            .padding(.vertical, 4)
            .background(.quaternary.opacity(0.5), in: .rect(cornerRadius: 8))
            HStack {
                Button(L("取消", "Cancel")) { model.answerUnusableNames(.cancel) }.keyboardShortcut(.cancelAction)
                Spacer()
                Button(L("保留原名", "Keep Names")) { model.answerUnusableNames(.keep) }
                    .disabled(someTooLong)
                    .help(someTooLong ? L("有的名字太长，光盘存不下", "Some of the names are too long for the disc") : "")
                Button(L("改名后添加", "Rename and Add")) { model.answerUnusableNames(.fix) }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(20).frame(width: 520).interactiveDismissDisabled()
    }

    private static let row: CGFloat = 26

    private func name(_ text: String) -> some View {
        Text(text).lineLimit(1).truncationMode(.middle).frame(maxWidth: .infinity, alignment: .leading)
    }
}

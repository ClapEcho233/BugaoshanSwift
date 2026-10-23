import SwiftUI

/// 草稿式编辑表单（sheet）的外壳：标题 + 取消/保存工具栏 + 未保存修改拦截。
/// 表单从已保存的数据复制一份草稿，点「保存」才写回；有未保存修改时下滑关闭被拦下，「取消」先确认放弃。
/// 校园跑设置（跑步配置 / 定时）、课程编辑、课表设置共用
struct DraftEditorChrome: ViewModifier {
    let title: LocalizedStringKey
    let isDirty: Bool
    let canSave: Bool
    let saving: Bool
    let save: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var confirmDiscard = false

    func body(content: Content) -> some View {
        content
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消", role: .cancel) {
                        if isDirty { confirmDiscard = true } else { dismiss() }
                    }
                    .disabled(saving)
                    .confirmationDialog("放弃未保存的修改？", isPresented: $confirmDiscard, titleVisibility: .visible) {
                        Button("放弃修改", role: .destructive) { dismiss() }
                        Button("继续编辑", role: .cancel) {}
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    if saving {
                        ProgressView()
                    } else {
                        Button("保存", role: .confirm, action: save)
                            .disabled(!isDirty || !canSave)
                    }
                }
            }
            .interactiveDismissDisabled(isDirty || saving)
    }
}

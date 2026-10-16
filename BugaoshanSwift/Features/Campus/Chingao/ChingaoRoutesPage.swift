import SwiftUI
import UniformTypeIdentifiers

/// 路线管理：选择（写入配置草稿后返回）、从文件导入 KML/GPX、左滑删除、地图预览
struct ChingaoRoutesPage: View {
    @ObservedObject var model: ChingaoModel
    @Environment(\.dismiss) private var dismiss

    @State private var importing = false
    @State private var pendingFile: ChingaoPickedFile?
    @State private var mapRouteID: String?
    @State private var deleting: ChingaoRoute?
    @State private var actionError: String?

    var body: some View {
        List {
            if !model.routes.isEmpty {
                Section {
                    ForEach(model.routes) { route in
                        row(route)
                    }
                } footer: {
                    Text("点按选择路线；左滑删除。正在使用的路线需先在配置中换掉才能删除。")
                }
            }
        }
        .overlay {
            ListStateOverlay(
                isLoading: !model.routesLoaded,
                errorMessage: model.routes.isEmpty ? model.routesError : nil,
                isEmpty: model.routes.isEmpty,
                emptyTitle: "还没有路线",
                emptyIcon: "point.topleft.down.to.point.bottomright.curvepath",
                emptyDescription: "从文件导入连续的 KML 或 GPX 路线，路线需位于运动场地围栏内。"
            ) {
                Task { await model.loadRoutes() }
            }
        }
        .navigationTitle("路线")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("导入路线", systemImage: "plus") {
                    importing = true
                }
            }
        }
        .listRefreshable {
            await model.loadRoutes()
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: Self.trackTypes) { result in
            pick(result)
        }
        .sheet(item: $pendingFile) { file in
            ChingaoRouteUploadSheet(model: model, file: file) { route in
                model.draft.routeID = route.id
            }
        }
        .navigationDestination(item: $mapRouteID) { id in
            if let route = model.routes.first(where: { $0.id == id }) {
                ChingaoMapPage(route: route, field: model.selectedField)
            }
        }
        .alert("操作失败", isPresented: .init(
            get: { actionError != nil },
            set: { if !$0 { actionError = nil } })) {
            Button("好", role: .cancel) {}
        } message: {
            Text(verbatim: actionError ?? "")
        }
    }

    private func row(_ route: ChingaoRoute) -> some View {
        HStack(spacing: 12) {
            Button {
                model.draft.routeID = route.id
                dismiss()
            } label: {
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(verbatim: route.name)
                            .foregroundStyle(.primary)
                        Text(verbatim: detail(route))
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                    if route.id == model.draft.routeID {
                        Image(systemName: "checkmark")
                            .font(.body.weight(.semibold))
                            .foregroundStyle(.tint)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            Button("地图", systemImage: "map") {
                mapRouteID = route.id
            }
            .labelStyle(.iconOnly)
            .buttonStyle(.borderless)
        }
        .swipeActions {
            Button("删除", role: .destructive) {
                delete(route)
            }
        }
        .disabled(deleting?.id == route.id)
    }

    /// 2.03 公里 · 往返 · WGS-84 · 10月16日
    private func detail(_ route: ChingaoRoute) -> String {
        let system = route.coordinateSystem == "gcj02" ? "GCJ-02" : "WGS-84"
        let date = Date(milliseconds: route.createdAt).formatted(.dateTime.month(.abbreviated).day().beijingTime)
        return [ChingaoRouteSummary.text(route), system, date].joined(separator: " · ")
    }

    private func delete(_ route: ChingaoRoute) {
        deleting = route
        Task {
            defer { deleting = nil }
            do {
                try await model.deleteRoute(route)
            } catch {
                actionError = error.localizedDescription
            }
        }
    }

    // MARK: - 导入

    /// KML / GPX 多为动态 UTI，按扩展名构造
    private static let trackTypes: [UTType] = {
        let types = ["kml", "gpx"].compactMap { UTType(filenameExtension: $0) }
        return types.isEmpty ? [.xml] : types
    }()

    private func pick(_ result: Result<URL, Error>) {
        switch result {
        case .success(let url):
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            do {
                let data = try Data(contentsOf: url)
                guard data.count <= 8 << 20 else {
                    actionError = String(localized: "路线文件不能超过 8 MB")
                    return
                }
                pendingFile = ChingaoPickedFile(name: url.lastPathComponent, data: data)
            } catch {
                actionError = error.localizedDescription
            }
        case .failure(let error):
            actionError = error.localizedDescription
        }
    }
}

private struct ChingaoPickedFile: Identifiable {
    let id = UUID()
    let name: String
    let data: Data

    var baseName: String { (name as NSString).deletingPathExtension }
}

/// 上传前确认名称与坐标系
private struct ChingaoRouteUploadSheet: View {
    @ObservedObject var model: ChingaoModel
    let file: ChingaoPickedFile
    let onUploaded: (ChingaoRoute) -> Void
    @Environment(\.dismiss) private var dismiss

    @State private var name = ""
    @State private var coordinateSystem = "wgs84"
    @State private var uploading = false
    @State private var error: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("路线名称", text: $name, prompt: Text("路线名称"))
                    LabeledContent("文件") {
                        Text(verbatim: file.name)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }
                Section {
                    Picker("坐标系", selection: $coordinateSystem) {
                        Text(verbatim: "WGS-84").tag("wgs84")
                        Text(verbatim: "GCJ-02").tag("gcj02")
                    }
                    .pickerStyle(.segmented)
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets())
                } header: {
                    Text("坐标系")
                } footer: {
                    Text("GPS 记录、谷歌地球导出的 KML/GPX 是 WGS-84；从高德、腾讯等国内地图导出、已经加偏的路线选 GCJ-02，选错会整体偏移几百米。")
                }
                if let error {
                    Section {
                        NoticeRow(systemImage: "exclamationmark.circle", tint: .red) {
                            Text(verbatim: error)
                        }
                    }
                }
            }
            .navigationTitle("导入路线")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消", role: .cancel) { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    if uploading {
                        ProgressView()
                    } else {
                        Button("上传", role: .confirm) { upload() }
                            .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                }
            }
            .interactiveDismissDisabled(uploading)
        }
        .onAppear {
            if name.isEmpty { name = file.baseName }
        }
    }

    private func upload() {
        uploading = true
        error = nil
        Task {
            defer { uploading = false }
            do {
                let route = try await model.uploadRoute(
                    name: name.trimmingCharacters(in: .whitespaces),
                    coordinateSystem: coordinateSystem, fileName: file.name, data: file.data)
                onUploaded(route)
                dismiss()
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}

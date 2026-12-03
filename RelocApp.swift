//
//  RelocApp.swift
//

import SwiftUI
import PhotosUI

@main
struct RelocApp: App {
    var body: some Scene {
        WindowGroup { ContentView() }
    }
}

struct ContentView: View {

    @StateObject private var editor = LiveEditor()
    @State private var showPicker = false
    @State private var showPanel = false

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            WebShellView()
                .ignoresSafeArea(.container, edges: .bottom)

            // 实况修改入口
            Button {
                showPicker = true
            } label: {
                Label("实况修改", systemImage: "livephoto")
                    .font(.system(size: 14, weight: .semibold))
                    .padding(.horizontal, 16).padding(.vertical, 11)
                    .background(.ultraThinMaterial, in: Capsule())
                    .overlay(Capsule().stroke(.white.opacity(0.35), lineWidth: 0.5))
            }
            .padding(.trailing, 14)
            .padding(.bottom, 96)
        }
        .sheet(isPresented: $showPicker) {
            LivePicker { asset in
                showPicker = false
                editor.process(asset: asset, params: editor.params) { ok in
                    showPanel = true
                }
            }
        }
        .overlay(alignment: .top) {
            if editor.busy || !editor.status.isEmpty {
                Text(editor.status)
                    .font(.system(size: 13, weight: .medium))
                    .padding(.horizontal, 14).padding(.vertical, 9)
                    .background(.regularMaterial, in: Capsule())
                    .padding(.top, 52)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .animation(.easeOut(duration: 0.2), value: editor.status)
    }
}

// MARK: - 相册选择（限定实况）

struct LivePicker: UIViewControllerRepresentable {
    let onPick: (PHAsset) -> Void
    @Environment(\.dismiss) private var dismiss

    func makeUIViewController(context: Context) -> PHPickerViewController {
        var cfg = PHPickerConfiguration(photoLibrary: .shared())
        cfg.filter = .any(of: [.images, .livePhotos])
        cfg.preferredAssetRepresentationMode = .current
        cfg.selectionLimit = 1
        let vc = PHPickerViewController(configuration: cfg)
        vc.delegate = context.coordinator
        return vc
    }

    func updateUIViewController(_ vc: PHPickerViewController, context: Context) {}

    func makeCoordinator() -> Coord { Coord(self) }

    final class Coord: NSObject, PHPickerViewControllerDelegate {
        let parent: LivePicker
        init(_ p: LivePicker) { parent = p }

        func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
            guard let r = results.first,
                  let id = r.assetIdentifier,
                  let asset = PHAsset.fetchAssets(withLocalIdentifiers: [id], options: nil).firstObject
            else { parent.dismiss(); return }
            parent.onPick(asset)
        }
    }
}

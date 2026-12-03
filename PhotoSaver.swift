//
//  PhotoSaver.swift
//  把网页传来的文件保存到相册；实况照片按 JPEG + MOV 同名配对写成一个 Live Photo
//

import Foundation
import Photos
import UIKit

final class PhotoSaver {

    private struct Pending {
        var image: Data?
        var video: Data?
        var createdAt: Date
    }

    private var pending: [String: Pending] = [:]   // key = 去扩展名的文件名
    private let queue = DispatchQueue(label: "reloc.photo.saver")
    private let pairWindow: TimeInterval = 2.0    // 等配对的时间窗

    /// 网页每发一个文件调用一次
    func enqueue(fileName: String, ext: String, mime: String, data: Data) {
        let key = (fileName as NSString).deletingPathExtension.lowercased()

        queue.async {
            var slot = self.pending[key] ?? Pending(image: nil, video: nil, createdAt: Date())
            slot.createdAt = Date()

            let isVideo = ["mov", "mp4", "m4v"].contains(ext) || mime.hasPrefix("video/")
            if isVideo { slot.video = data } else { slot.image = data }
            self.pending[key] = slot

            // 两类都到齐 → 立刻按实况保存
            if slot.image != nil && slot.video != nil {
                self.pending.removeValue(forKey: key)
                self.saveLive(photo: slot.image!, video: slot.video!, name: fileName)
                return
            }

            // 单文件：等一个配对窗口再单独保存
            DispatchQueue.global().asyncAfter(deadline: .now() + self.pairWindow) {
                self.queue.async {
                    guard let cur = self.pending[key],
                          Date().timeIntervalSince(cur.createdAt) >= self.pairWindow else { return }
                    self.pending.removeValue(forKey: key)
                    if let img = cur.image { self.saveImage(img, name: fileName) }
                    if let vid = cur.video { self.saveVideo(vid, name: fileName) }
                }
            }
        }
    }

    // MARK: - 实况（JPEG + MOV）

    private func saveLive(photo: Data, video: Data, name: String) {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("lp_\(UUID().uuidString).mov")
        do {
            try video.write(to: tmp)
        } catch {
            saveImage(photo, name: name); saveVideo(video, name: name); return
        }

        PHPhotoLibrary.shared().performChanges({
            let req = PHAssetCreationRequest.forAsset()
            let opts = PHAssetResourceCreationOptions()
            req.addResource(with: .photo, data: photo, options: opts)
            let vOpts = PHAssetResourceCreationOptions()
            vOpts.shouldMoveFile = true
            req.addResource(with: .pairedVideo, fileURL: tmp, options: vOpts)
        }) { ok, err in
            if !ok {
                // 配对失败就拆开单独存，至少不丢文件
                self.saveImage(photo, name: name)
                self.saveVideo(video, name: name)
            }
            try? FileManager.default.removeItem(at: tmp)
        }
    }

    // MARK: - 普通图片 / 视频

    func saveImage(_ data: Data, name: String) {
        PHPhotoLibrary.shared().performChanges({
            let req = PHAssetCreationRequest.forAsset()
            req.addResource(with: .photo, data: data, options: nil)
        }, completionHandler: nil)
    }

    func saveVideo(_ data: Data, name: String) {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("v_\(UUID().uuidString).mov")
        do { try data.write(to: tmp) } catch { return }

        PHPhotoLibrary.shared().performChanges({
            let req = PHAssetCreationRequest.forAsset()
            let opts = PHAssetResourceCreationOptions()
            opts.shouldMoveFile = true
            req.addResource(with: .video, fileURL: tmp, options: opts)
        }, completionHandler: nil)
    }
}
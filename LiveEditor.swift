//
//  LiveEditor.swift
//  实况照片（Live Photo）修改：拆 JPEG + MOV → 改 EXIF / GPS / 时间 / 镜头 → 重新配对保存
//
//  Live Photo 的配对靠 JPEG 的 MakerApple(17) 与 MOV 里的同一 UUID。
//  只改主图、不碰 UUID，配对关系保持不变；MOV 侧的元数据同步写入同样参数。
//

import Foundation
import Photos
import PhotosUI
import ImageIO
import UniformTypeIdentifiers
import AVFoundation
import CoreLocation
import SwiftUI

// MARK: - 参数模型

struct LensParams {
    var lensModel: String = "iPhone 16 Pro back camera 6.86mm f/1.78"
    var make: String = "Apple"
    var model: String = "iPhone 16 Pro"
    var fNumber: Double = 1.78
    var exposureTime: Double = 1.0 / 120.0
    var iso: Int = 64
    var focalLength: Double = 6.86
    var focalLength35: Int = 24
    var date: Date = Date()
    var latitude: Double = 31.230416
    var longitude: Double = 121.473701
    /// 是否使用英文镜头串（iOS 相册「镜头信息」要显示就得用真机格式）
    var useEnglishLens: Bool = true

    var lensDisplay: String {
        useEnglishLens ? lensModel : "后置摄像头"
    }
}

// MARK: - 编辑器

@MainActor
final class LiveEditor: ObservableObject {

    @Published var params = LensParams()
    @Published var status: String = ""
    @Published var busy = false

    /// 从相册选一个实况并处理
    func pickAndEdit(picker: PHPickerViewController) {
        // 由调用方传入 picker，见 ContentView
    }

    /// 处理一个 Live Photo 资产
    func process(asset: PHAsset, params p: LensParams, completion: @escaping (Bool) -> Void) {
        guard asset.mediaSubtypes.contains(.photoLive) else {
            status = "这不是实况照片"
            completion(false)
            return
        }
        busy = true
        status = "读取原图与配对视频…"

        let res = PHAssetResource.assetResources(for: asset)
        guard let photoRes = res.first(where: { $0.type == .photo }),
              let videoRes = res.first(where: { $0.type == .pairedVideo })
        else {
            busy = false; status = "找不到实况的图片或视频资源"; completion(false); return
        }

        let photoData = NSMutableData()
        let videoTmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("lp_in_\(UUID().uuidString).mov")

        PHAssetResourceManager.default().requestData(for: photoRes, options: nil) { chunk in
            photoData.append(chunk)
        } completionHandler: { err in
            guard err == nil else {
                Task { @MainActor in self.busy = false; self.status = "读取图片失败"; completion(false) }
                return
            }
            PHAssetResourceManager.default().writeData(for: videoRes, toFile: videoTmp, options: nil) { err2 in
                guard err2 == nil else {
                    Task { @MainActor in self.busy = false; self.status = "读取视频失败"; completion(false) }
                    return
                }
                Task { @MainActor in
                    self.status = "写入参数…"
                    do {
                        let newPhoto = try self.rewriteJPEG(photoData as Data, params: p)
                        try await self.rewriteMOV(at: videoTmp, params: p)
                        try await self.saveLive(photo: newPhoto, video: videoTmp)
                        self.status = "已保存到相册"
                        self.busy = false
                        completion(true)
                    } catch {
                        self.status = "处理失败：\(error.localizedDescription)"
                        self.busy = false
                        completion(false)
                    }
                }
            }
        }
    }

    // MARK: - 写 JPEG 的 EXIF / GPS

    private func rewriteJPEG(_ data: Data, params p: LensParams) throws -> Data {
        guard let src = CGImageSourceCreateWithData(data as CFData, nil),
              let uti = CGImageSourceGetType(src) else { throw Err.encode }

        let outData = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(outData, uti, 1, nil) else { throw Err.encode }

        var props = (CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [String: Any]) ?? [:]

        let df = DateFormatter()
        df.dateFormat = "yyyy:MM:dd HH:mm:ss"

        // ---- EXIF ----
        var exif = (props[kCGImagePropertyExifDictionary as String] as? [String: Any]) ?? [:]
        exif[kCGImagePropertyExifDateTimeOriginal as String] = df.string(from: p.date)
        exif[kCGImagePropertyExifDateTimeDigitized as String] = df.string(from: p.date)
        exif[kCGImagePropertyExifFNumber as String] = p.fNumber
        exif[kCGImagePropertyExifExposureTime as String] = p.exposureTime
        exif[kCGImagePropertyExifISOSpeedRatings as String] = [p.iso]
        exif[kCGImagePropertyExifFocalLength as String] = p.focalLength
        exif[kCGImagePropertyExifFocalLenIn35mmFilm as String] = p.focalLength35
        exif[kCGImagePropertyExifLensModel as String] = p.lensDisplay
        props[kCGImagePropertyExifDictionary as String] = exif

        // ---- TIFF ----
        var tiff = (props[kCGImagePropertyTIFFDictionary as String] as? [String: Any]) ?? [:]
        tiff[kCGImagePropertyTIFFMake as String] = p.make
        tiff[kCGImagePropertyTIFFModel as String] = p.model
        tiff[kCGImagePropertyTIFFDateTime as String] = df.string(from: p.date)
        props[kCGImagePropertyTIFFDictionary as String] = tiff

        // ---- GPS ----
        props[kCGImagePropertyGPSDictionary as String] = [
            kCGImagePropertyGPSLatitude as String: abs(p.latitude),
            kCGImagePropertyGPSLatitudeRef as String: p.latitude >= 0 ? "N" : "S",
            kCGImagePropertyGPSLongitude as String: abs(p.longitude),
            kCGImagePropertyGPSLongitudeRef as String: p.longitude >= 0 ? "E" : "W",
            kCGImagePropertyGPSDateStamp as String: df.string(from: p.date),
        ]

        CGImageDestinationAddImageFromSource(dest, src, 0, props as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { throw Err.encode }
        return outData as Data
    }

    // MARK: - 写 MOV 的元数据

    private func rewriteMOV(at url: URL, params p: LensParams) async throws {
        let asset = AVURLAsset(url: url)
        guard let exporter = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetPassthrough) else {
            throw Err.export
        }

        let df = ISO8601DateFormatter()
        func meta(_ id: AVMetadataIdentifier, _ value: String) -> AVMutableMetadataItem {
            let it = AVMutableMetadataItem()
            it.identifier = id
            it.value = value as NSString
            it.extendedLanguageTag = "und"
            return it
        }

        let created = AVMutableMetadataItem()
        created.identifier = .commonIdentifierCreationDate
        created.value = df.string(from: p.date) as NSString

        let make = meta(.quickTimeMetadataMake, p.make)
        let model = meta(.quickTimeMetadataModel, p.model)
        let lens = meta(.quickTimeMetadataLensModel, p.lensDisplay)
        let software = meta(.quickTimeMetadataSoftware, "Lens")

        var items: [AVMetadataItem] = [created, make, model, lens, software]

        // 光圈 / 焦距 写进 QuickTime 的扩展字段
        let fnum = AVMutableMetadataItem()
        fnum.keySpace = .quickTimeMetadata
        fnum.key = "com.apple.quicktime.camera.focal-length" as NSString
        fnum.value = String(format: "%.2f", p.focalLength) as NSString
        items.append(fnum)

        exporter.metadata = items

        let out = FileManager.default.temporaryDirectory
            .appendingPathComponent("lp_out_\(UUID().uuidString).mov")
        exporter.outputURL = out
        exporter.outputFileType = .mov

        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            exporter.exportAsynchronously {
                cont.resume()
            }
        }
        guard exporter.status == .completed else { throw Err.export }

        try? FileManager.default.removeItem(at: url)
        try FileManager.default.moveItem(at: out, to: url)
    }

    // MARK: - 配对保存

    private func saveLive(photo: Data, video: URL) async throws {
        try await PHPhotoLibrary.shared().performChanges {
            let req = PHAssetCreationRequest.forAsset()
            req.addResource(with: .photo, data: photo, options: nil)
            let o = PHAssetResourceCreationOptions()
            o.shouldMoveFile = true
            req.addResource(with: .pairedVideo, fileURL: video, options: o)
        }
        try? FileManager.default.removeItem(at: video)
    }

    enum Err: LocalizedError {
        case encode, export
        var errorDescription: String? {
            switch self {
            case .encode: return "图片重写失败"
            case .export: return "视频重写失败"
            }
        }
    }
}
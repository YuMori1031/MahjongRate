//
//  ProfileImageEncoding.swift
//  MahjongRate
//
//  Created by Yusuke Mori on 2026/12/31.
//

import Foundation
import UIKit
import ImageIO
import UniformTypeIdentifiers

/// Uploaded profile icons are bounded JPEG thumbnails, not the original camera file.
enum ProfileImageEncoding {
    static let maximumDimension = 1024

    enum Failure: LocalizedError {
        case invalid
        var errorDescription: String? { "画像の変換に失敗しました。別の画像を選択してください。" }
    }

    static func thumbnailJPEG(from data: Data) throws -> Data {
        guard !data.isEmpty, data.count <= ProfileImagePath.maximumBytes,
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              let type = CGImageSourceGetType(source), (type as String) == UTType.jpeg.identifier,
              let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: maximumDimension
              ] as CFDictionary),
              thumbnail.width > 0, thumbnail.height > 0,
              thumbnail.width <= maximumDimension, thumbnail.height <= maximumDimension
        else { throw Failure.invalid }

        let image = UIImage(cgImage: thumbnail)
        for quality in [0.85, 0.7, 0.55, 0.4] {
            if let encoded = image.jpegData(compressionQuality: quality),
               !encoded.isEmpty, encoded.count <= ProfileImagePath.maximumBytes {
                return encoded
            }
        }
        throw Failure.invalid
    }
}

#!/usr/bin/env swift
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

let canvasSize = 256
let safeBoxSize = 220
let visibleAlpha = 8

struct IconError: Error, CustomStringConvertible {
    let description: String
}

struct Bitmap {
    let context: CGContext
    let width: Int
    let height: Int

    init(width: Int, height: Int) throws {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(
                  data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                  space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              )
        else { throw IconError(description: "cannot create a \(width)x\(height) bitmap") }
        self.context = context
        self.width = width
        self.height = height
    }

    init(image: CGImage) throws {
        try self.init(width: image.width, height: image.height)
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
    }

    func alpha(column: Int, row: Int) -> Int {
        guard let data = context.data else { return 0 }
        return Int(data.load(fromByteOffset: row * context.bytesPerRow + column * 4 + 3,
                             as: UInt8.self))
    }

    var cornerAlphas: [Int] {
        [0, height - 1].flatMap { row in
            [0, width - 1].map { alpha(column: $0, row: row) }
        }
    }

    var visibleBounds: CGRect? {
        var columns = IndexSet()
        var rows = IndexSet()
        for row in 0 ..< height {
            for column in 0 ..< width where alpha(column: column, row: row) > visibleAlpha {
                columns.insert(column)
                rows.insert(row)
            }
        }
        guard let left = columns.first, let right = columns.last,
              let top = rows.first, let bottom = rows.last else { return nil }
        return CGRect(x: left, y: top, width: right - left + 1, height: bottom - top + 1)
    }
}

func readImage(_ path: String) throws -> (image: CGImage, isPNG: Bool) {
    guard let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil),
          let image = CGImageSourceCreateImageAtIndex(source, 0, nil)
    else { throw IconError(description: "\(path): cannot decode image") }
    return (image, CGImageSourceGetType(source) as String? == UTType.png.identifier)
}

func normalize(input: String, output: String) throws {
    let source = try Bitmap(image: readImage(input).image)
    guard source.cornerAlphas.contains(where: { $0 < 255 }) else {
        throw IconError(description: "\(input): opaque background; remove it first")
    }
    guard let bounds = source.visibleBounds,
          let cropped = source.context.makeImage()?.cropping(to: bounds)
    else { throw IconError(description: "\(input): image is empty") }

    let scale = CGFloat(safeBoxSize) / max(bounds.width, bounds.height)
    let size = CGSize(width: bounds.width * scale, height: bounds.height * scale)
    let canvas = try Bitmap(width: canvasSize, height: canvasSize)
    canvas.context.interpolationQuality = .high
    canvas.context.draw(cropped, in: CGRect(
        x: (CGFloat(canvasSize) - size.width) / 2, y: (CGFloat(canvasSize) - size.height) / 2,
        width: size.width, height: size.height
    ))

    let url = URL(fileURLWithPath: output) as CFURL
    guard let image = canvas.context.makeImage(),
          let destination = CGImageDestinationCreateWithURL(
              url, UTType.png.identifier as CFString, 1, nil
          )
    else { throw IconError(description: "\(output): cannot create PNG") }
    CGImageDestinationAddImage(destination, image, nil)
    guard CGImageDestinationFinalize(destination) else {
        throw IconError(description: "\(output): cannot write PNG")
    }
}

func check(_ path: String) throws {
    let (image, isPNG) = try readImage(path)
    let hasAlpha = ![.none, .noneSkipFirst, .noneSkipLast].contains(image.alphaInfo)
    guard isPNG, image.width == canvasSize, image.height == canvasSize,
          image.colorSpace?.model == .rgb, image.bitsPerComponent == 8, hasAlpha
    else { throw IconError(description: "\(path): not a 256x256 8-bit RGBA PNG") }
    let bitmap = try Bitmap(image: image)
    guard bitmap.cornerAlphas.allSatisfy({ $0 == 0 }) else {
        throw IconError(description: "\(path): corners are not transparent")
    }
    guard let bounds = bitmap.visibleBounds else {
        throw IconError(description: "\(path): image is empty")
    }
    let center = CGFloat(canvasSize) / 2
    guard abs(bounds.midX - center) <= 1, abs(bounds.midY - center) <= 1 else {
        throw IconError(description: "\(path): silhouette is not centered: \(bounds)")
    }
    print("\(path): ok, silhouette \(Int(bounds.width))x\(Int(bounds.height))")
}

let arguments = Array(CommandLine.arguments.dropFirst())
do {
    guard arguments.count == 2 else {
        throw IconError(description: """
        usage: normalize-hardware-icon.swift <input> <output.png>
               normalize-hardware-icon.swift --check <file.png>
        """)
    }
    if arguments[0] == "--check" {
        try check(arguments[1])
    } else {
        try normalize(input: arguments[0], output: arguments[1])
    }
} catch {
    FileHandle.standardError.write(Data("\(error)\n".utf8))
    exit(1)
}

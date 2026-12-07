#!/usr/bin/env swift
// Cuts a window out of a full-screen capture, with macOS's continuous 16pt corners.
// Usage: crop.swift <screen.png> <x> <y> <width> <height> <scale> <out.png>   (points from the top-left; scale is px/pt)
import AppKit
import ImageIO
import SwiftUI

let arguments = CommandLine.arguments
let numbers = arguments.count == 8 ? arguments[2...6].compactMap { Double($0) } : []
guard numbers.count == 5,
      let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: arguments[1]) as CFURL, nil),
      let screen = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
    print("usage: crop.swift <screen.png> <x> <y> <width> <height> <scale> <out.png>")
    exit(2)
}
let scale = numbers[4]
let rect = CGRect(x: numbers[0] * scale, y: numbers[1] * scale, width: numbers[2] * scale, height: numbers[3] * scale)
guard let window = screen.cropping(to: rect) else {
    print("the frame isn't on the screen")
    exit(1)
}

let width = window.width, height = window.height
let context = CGContext(
    data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
    space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
)!
// A pixel in from the edge, leaving out antialiasing blended with whatever was behind the window.
let bounds = CGRect(x: 0, y: 0, width: width, height: height)
context.addPath(RoundedRectangle(cornerRadius: 16 * scale - 1, style: .continuous).path(in: bounds.insetBy(dx: 1, dy: 1)).cgPath)
context.clip()
context.draw(window, in: bounds)

let bitmap = NSBitmapImageRep(cgImage: context.makeImage()!)
try bitmap.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: arguments[7]))

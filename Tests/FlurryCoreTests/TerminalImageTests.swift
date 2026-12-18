import XCTest
@testable import FlurryCore

final class TerminalImageTests: XCTestCase {
    func testTheMarkIsDrawnAtTheSizeAsked() {
        let pixels = LogoRaster.rgba(size: 48, style: .ember)
        XCTAssertEqual(pixels.count, 48 * 48 * 4)
        // The corner is outside the rounded keycap; the middle of the top edge is inside it.
        XCTAssertEqual(pixels[3], 0)
        let topMiddle = (1 * 48 + 24) * 4
        XCTAssertEqual(pixels[topMiddle + 3], 255)
        XCTAssertEqual([pixels[topMiddle], pixels[topMiddle + 1], pixels[topMiddle + 2]], [0xFF, 0x6A, 0x3D])
        // The tall bar crosses the centre, in the night colour.
        let centre = (24 * 48 + 24) * 4
        XCTAssertEqual([pixels[centre], pixels[centre + 1], pixels[centre + 2]], [0x0B, 0x12, 0x20])
    }

    func testTheIconLeavesItsMargin() {
        let pixels = LogoRaster.rgba(size: 64, style: .night, inset: 100.0 / 1024)
        // Halfway down the left edge is margin; a little further in is keycap.
        XCTAssertEqual(pixels[(32 * 64 + 2) * 4 + 3], 0)
        XCTAssertEqual(pixels[(32 * 64 + 10) * 4 + 3], 255)
    }

    func testThePNGIsAPNG() throws {
        let png = try XCTUnwrap(LogoRaster.png(size: 32, style: .night))
        XCTAssertEqual(Array(png.prefix(8)), [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
    }

    func testKittyChunksCarryTheWholeFileAndOnlyTheLastEndsIt() throws {
        let png = Data((0..<10_000).map { UInt8($0 % 251) })
        let out = TerminalImage.kitty(png: png, columns: 6, rows: 3)
        let chunks = out.components(separatedBy: "\u{1B}\\").filter { !$0.isEmpty }
        XCTAssertGreaterThan(chunks.count, 1)
        var payload = ""
        for (index, chunk) in chunks.enumerated() {
            XCTAssertTrue(chunk.hasPrefix("\u{1B}_G"))
            let parts = chunk.dropFirst(3).split(separator: ";", maxSplits: 1)
            XCTAssertEqual(parts.count, 2)
            XCTAssertLessThanOrEqual(parts[1].count, 4096)
            XCTAssertTrue(parts[0].hasSuffix(index == chunks.count - 1 ? "m=0" : "m=1"))
            // Only the first chunk says what the picture is and how big to show it.
            XCTAssertEqual(parts[0].contains("f=100"), index == 0)
            XCTAssertEqual(parts[0].contains("c=6,r=3"), index == 0)
            payload += parts[1]
        }
        XCTAssertEqual(Data(base64Encoded: payload), png)
    }

    /// Reads a Sixel picture back into colour indexes, by the format's rules.
    private func decode(_ sixel: String) -> (width: Int, height: Int, pixels: [[Int]: Int]) {
        var body = Substring(sixel)
        body = body[body.index(after: body.firstIndex(of: "q")!)...].dropLast(2)
        var pixels: [[Int]: Int] = [:]
        var x = 0, y = 0, colour = 0, width = 0, height = 0
        var index = body.startIndex
        func number() -> Int {
            var value = 0
            while index < body.endIndex, let digit = body[index].wholeNumberValue { value = value * 10 + digit; index = body.index(after: index) }
            return value
        }
        while index < body.endIndex {
            let character = body[index]
            index = body.index(after: index)
            var repeatCount = 1
            var cell = character
            switch character {
            case "\"":
                var values: [Int] = []
                repeat { values.append(number()); if index < body.endIndex, body[index] == ";" { index = body.index(after: index) } else { break } } while true
                width = values[2]; height = values[3]
                continue
            case "#":
                colour = number()
                // A definition carries four more numbers; a selection none.
                while index < body.endIndex, body[index] == ";" { index = body.index(after: index); _ = number() }
                continue
            case "$": x = 0; continue
            case "-": x = 0; y += 6; continue
            case "!":
                repeatCount = number()
                cell = body[index]
                index = body.index(after: index)
            default: break
            }
            let bits = Int(cell.asciiValue!) - 63
            for _ in 0..<repeatCount {
                for row in 0..<6 where bits >> row & 1 == 1 { pixels[[x, y + row]] = colour }
                x += 1
            }
        }
        return (width, height, pixels)
    }

    func testSixelPaintsEveryOpaquePixelInItsNearestColourAndLeavesTheRestAlone() {
        let size = 20
        let rgba = LogoRaster.rgba(size: size, style: .ember)
        let palette = [LogoRaster.night, LogoRaster.emberColor]
        let out = TerminalImage.sixel(rgba: rgba, width: size, height: size, palette: palette)
        XCTAssertTrue(out.hasPrefix("\u{1B}P0;1;0q\"1;1;20;20#0;2;"))
        XCTAssertTrue(out.hasSuffix("\u{1B}\\"))
        let decoded = decode(out)
        XCTAssertEqual(decoded.width, size)
        XCTAssertEqual(decoded.height, size)
        for y in 0..<size {
            for x in 0..<size {
                let o = (y * size + x) * 4
                guard rgba[o + 3] >= 128 else {
                    XCTAssertNil(decoded.pixels[[x, y]], "(\(x), \(y)) is see-through and must stay unpainted")
                    continue
                }
                func distance(_ c: (r: UInt8, g: UInt8, b: UInt8)) -> Int {
                    let dr = Int(rgba[o]) - Int(c.r), dg = Int(rgba[o + 1]) - Int(c.g), db = Int(rgba[o + 2]) - Int(c.b)
                    return dr * dr + dg * dg + db * db
                }
                XCTAssertEqual(decoded.pixels[[x, y]], distance(palette[0]) <= distance(palette[1]) ? 0 : 1, "(\(x), \(y))")
            }
        }
    }

    func testSixelOfNothingIsNothing() {
        XCTAssertEqual(TerminalImage.sixel(rgba: [], width: 4, height: 4, palette: [LogoRaster.night]), "")
    }
}

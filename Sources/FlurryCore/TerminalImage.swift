import Foundation

/// Two ways to put a small picture in a terminal, as the bytes to write. Pure functions: which
/// one a terminal understands is decided by the caller.
public enum TerminalImage {
    static let escape = "\u{1B}"

    // MARK: Kitty graphics protocol

    /// A PNG shown `columns` by `rows` character cells big, at the cursor. The payload is base64
    /// in chunks of at most 4096 bytes, each but the last marked `m=1`, as the protocol asks.
    public static func kitty(png: Data, columns: Int, rows: Int) -> String {
        let encoded = Array(png.base64EncodedString().utf8)
        var out = ""
        var start = 0
        repeat {
            let end = min(start + 4096, encoded.count)
            let more = end < encoded.count ? 1 : 0
            // Only the first chunk carries the keys that say what the data is and where it goes.
            let keys = start == 0 ? "f=100,a=T,t=d,q=2,c=\(columns),r=\(rows),m=\(more)" : "m=\(more)"
            out += "\(escape)_G\(keys);" + String(decoding: encoded[start..<end], as: UTF8.self) + "\(escape)\\"
            start = end
        } while start < encoded.count
        return out
    }

    // MARK: Sixel

    /// RGBA pixels (straight alpha, rows top to bottom) as a Sixel picture. Pixels less than half
    /// opaque are left unpainted, so the terminal's own background shows through. `palette` is the
    /// colours to draw with; each pixel takes the nearest.
    public static func sixel(rgba: [UInt8], width: Int, height: Int, palette: [(r: UInt8, g: UInt8, b: UInt8)]) -> String {
        guard width > 0, height > 0, rgba.count >= width * height * 4, !palette.isEmpty else { return "" }
        // -1 marks a pixel that stays unpainted.
        var indexed = [Int](repeating: -1, count: width * height)
        for pixel in 0..<(width * height) {
            let o = pixel * 4
            guard rgba[o + 3] >= 128 else { continue }
            var best = 0
            var bestDistance = Int.max
            for (index, c) in palette.enumerated() {
                let dr = Int(rgba[o]) - Int(c.r), dg = Int(rgba[o + 1]) - Int(c.g), db = Int(rgba[o + 2]) - Int(c.b)
                let distance = dr * dr + dg * dg + db * db
                if distance < bestDistance { bestDistance = distance; best = index }
            }
            indexed[pixel] = best
        }

        // P2=1: pixels no colour paints keep the background. Then the raster size.
        var out = "\(escape)P0;1;0q\"1;1;\(width);\(height)"
        for (index, c) in palette.enumerated() {
            // Colours are given in percent of full.
            out += "#\(index);2;\(Int(c.r) * 100 / 255);\(Int(c.g) * 100 / 255);\(Int(c.b) * 100 / 255)"
        }
        for band in stride(from: 0, to: height, by: 6) {
            var wroteColour = false
            for colour in palette.indices {
                var cells = [UInt8](repeating: 0, count: width)
                var used = false
                for x in 0..<width {
                    var bits: UInt8 = 0
                    for row in 0..<6 where band + row < height && indexed[(band + row) * width + x] == colour {
                        bits |= 1 << UInt8(row)
                    }
                    cells[x] = bits
                    if bits != 0 { used = true }
                }
                guard used else { continue }
                // `$` returns to the start of the band for the next colour.
                if wroteColour { out += "$" }
                wroteColour = true
                out += "#\(colour)"
                var x = 0
                while x < width {
                    var run = 1
                    while x + run < width, cells[x + run] == cells[x] { run += 1 }
                    let character = String(UnicodeScalar(63 + cells[x]))
                    out += run > 3 ? "!\(run)\(character)" : String(repeating: character, count: run)
                    x += run
                }
            }
            out += "-"
        }
        return out + "\(escape)\\"
    }
}

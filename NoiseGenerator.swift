import Foundation
import simd

// Simple 3D noise generator (simplified version of Simplex noise)
class NoiseGenerator {
    private var seed: UInt32

    init(seed: UInt32 = 0) {
        self.seed = seed
    }

    // Simple hash function with better distribution
    private func hash(_ x: Float, _ y: Float, _ z: Float) -> Float {
        // Convert Float to UInt32 bit pattern for hashing
        let xBits = x.bitPattern
        let yBits = y.bitPattern
        let zBits = z.bitPattern

        // Use prime numbers for better hash distribution
        var n = UInt32(truncatingIfNeeded: xBits)
        n = n &* 73856093 &+ UInt32(truncatingIfNeeded: yBits)
        n = n &* 19349663 &+ UInt32(truncatingIfNeeded: zBits)
        n = n &* 83492791

        // Mix bits for better distribution (MurmurHash style)
        n ^= n >> 16
        n &*= 0x85ebca6b
        n ^= n >> 13
        n &*= 0xc2b2ae35
        n ^= n >> 16

        return Float(n) / Float(UInt32.max)
    }

    // 3D noise function with smooth interpolation
    func noise3D(_ x: Float, _ y: Float, _ z: Float) -> Float {
        // Get integer coordinates
        let xi = floor(x)
        let yi = floor(y)
        let zi = floor(z)

        // Get fractional parts for interpolation
        let xf = x - xi
        let yf = y - yi
        let zf = z - zi

        // Smooth step function for interpolation
        func smoothStep(_ t: Float) -> Float {
            return t * t * (3.0 - 2.0 * t)
        }

        let u = smoothStep(xf)
        let v = smoothStep(yf)
        let w = smoothStep(zf)

        // Get hash values at 8 corners of the cube
        let h000 = hash(xi, yi, zi)
        let h100 = hash(xi + 1, yi, zi)
        let h010 = hash(xi, yi + 1, zi)
        let h110 = hash(xi + 1, yi + 1, zi)
        let h001 = hash(xi, yi, zi + 1)
        let h101 = hash(xi + 1, yi, zi + 1)
        let h011 = hash(xi, yi + 1, zi + 1)
        let h111 = hash(xi + 1, yi + 1, zi + 1)

        // Trilinear interpolation
        let x00 = h000 * (1.0 - u) + h100 * u
        let x10 = h010 * (1.0 - u) + h110 * u
        let x01 = h001 * (1.0 - u) + h101 * u
        let x11 = h011 * (1.0 - u) + h111 * u

        let y0 = x00 * (1.0 - v) + x10 * v
        let y1 = x01 * (1.0 - v) + x11 * v

        let result = y0 * (1.0 - w) + y1 * w

        // Return value between -1 and 1
        return (result - 0.5) * 2.0
    }

    // Smooth noise with time
    func noise3DWithTime(_ x: Float, _ y: Float, _ z: Float, time: Float) -> Float {
        return noise3D(
            x * 1.5 + time * 0.3,
            y * 1.5 + time * 0.35,
            z * 1.5 + time * 0.4
        )
    }
}


import Foundation
import Metal

/// Resources compiled into the PendaEngine package bundle.
enum EngineResources {
    /// The package's shaders, compiled by the build into default.metallib.
    static func makeLibrary(device: any MTLDevice) throws -> any MTLLibrary {
        try device.makeDefaultLibrary(bundle: .module)
    }
}

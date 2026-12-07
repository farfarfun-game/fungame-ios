import Foundation

/// Swift FFI protocol matching `fungame_core.h` (`fg_native_*` 64-bit C-ABI).
///
/// The iOS thin shell renders `@farfarfun/fungame-web` (with `fungame_core.wasm`) inside
/// WKWebView by default; when linking `libfungame_core.a` / `.xcframework`, native callers
/// invoke the exact same 100-game Rust core directly through this interface.
public protocol RustCoreBridge {
    func supportedGameIds() throws -> [UInt32]
    func createSession(gameId: UInt32, levelJson: String) throws -> String
    func dispatch(handle: UInt32, actionJson: String) throws -> String
    func snapshot(handle: UInt32) throws -> String
    func finalize(handle: UInt32, ctxJson: String) throws -> String
    func destroy(handle: UInt32)
}

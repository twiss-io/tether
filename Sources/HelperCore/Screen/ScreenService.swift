import Foundation
import RemoteCore

public protocol Screenshotting: Sendable {
    func captureMainDisplayJPEG(width: Int, quality: Double) async throws -> Data
}

/// Live screen streaming (implemented in ScreenStreamer).
public protocol ScreenService: Sendable {
    func displays() async -> [DisplayInfo]
    func start(displayId: UInt32?, maxWidth: Int,
               send: @escaping @Sendable (Frame) async -> Void,
               format: @escaping @Sendable (ServerMessage) async -> Void) async throws
    func stop() async
    func ack(_ seq: UInt32) async
    var isViewing: Bool { get async }
    var viewedDisplay: DisplayInfo? { get async }
}

/// Mouse and keyboard injection (implemented in InputInjector).
public protocol InputInjecting: Sendable {
    func inject(_ e: InputEvent, display: DisplayInfo) async
    /// Lets go of any held mouse button and keys (control ended, phone left).
    func releaseAll() async
}

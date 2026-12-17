//
//  TestStore.swift
//  teemoonTests
//
//  The in-memory store every unit test opens. A container held only by a test's local `let` dies at the test's last
//  line; its contexts reset, and a send, title or save task still running on that chat then traps the whole test host
//  with "This model instance was destroyed by calling ModelContext.reset". On a fast Mac those tasks end before the
//  test returns; on the slower hosted runner (public CI, 1.2.1) one did not. Each call is still its own store; this
//  only keeps it (and any context made here) alive until the test process exits.
//

import Foundation
import SwiftData
@testable import teemoon

enum TestStore {
    private static let kept = LockedBox<[AnyObject]>([])

    /// A fresh in-memory store of the app's models, alive until the process exits.
    static func inMemory() throws -> ModelContainer {
        try keep(ModelContainer(for: ChatThread.self, Message.self, ImageAttachment.self,
                                configurations: ModelConfiguration(isStoredInMemoryOnly: true)))
    }

    /// A context on a fresh in-memory store; the models it hands out never outlive it.
    static func context() throws -> ModelContext {
        try keep(ModelContext(inMemory()))
    }

    /// Keeps `object` (a container or a context) alive until the process exits.
    @discardableResult
    static func keep<T: AnyObject>(_ object: T) -> T {
        kept.withValue { $0.append(object) }
        return object
    }
}

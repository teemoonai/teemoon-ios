//
//  OfflineTitles.swift
//  teemoonTests
//

@testable import teemoon

extension ChatViewModel {
    /// Titles default on, and a title request builds its own HTTP transport (ChatTitleRequest.liveTransport), not the
    /// rig's model. This view model asks for no title at all: no live request (NoLiveNetGuard), and no detached
    /// titleTask left to fetch from a test's in-memory container after it is gone. A test about titles sets its own
    /// makeTitleTransport.
    static func offline() -> ChatViewModel {
        let vm = ChatViewModel()
        vm.makeTitleTransport = { _, _, _ in nil }
        return vm
    }
}

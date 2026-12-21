import Foundation

@MainActor
public protocol PasteDispatching: AnyObject {
    func dispatch(_ request: PasteRequest)
    func dispatchAsync(_ request: PasteRequest) async
}

public extension PasteDispatching {
    func dispatchAsync(_ request: PasteRequest) async {
        dispatch(request)
    }
}
